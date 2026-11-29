#import "unarchive.h"

#include "archive.h"
#include "archive_entry.h"
#include <stdint.h>
#include <string.h>

#define KLYX_UNARCHIVE_MAX_ENTRIES 100000ULL
#define KLYX_UNARCHIVE_MAX_ENTRY_BYTES (512ULL * 1024 * 1024)
#define KLYX_UNARCHIVE_MAX_TOTAL_BYTES (1024ULL * 1024 * 1024)
#define KLYX_UNARCHIVE_MAX_PATH_BYTES (32ULL * 1024 * 1024)

static int klyx_safe_archive_path(const char *path)
{
    if (!path || !*path || path[0] == '/' || strchr(path, '\\')) return 0;
    if (strlen(path) > 4096) return 0;
    const char *part = path;
    while (*part) {
        const char *slash = strchr(part, '/');
        size_t length = slash ? (size_t)(slash - part) : strlen(part);
        if ((!length && slash) || (length == 1 && part[0] == '.')
            || (length == 2 && part[0] == '.' && part[1] == '.')) return 0;
        if (!slash) break;
        part = slash + 1;
    }
    return 1;
}

static int
copy_data(struct archive *ar, struct archive *aw, NSProgress *progress,
          uint64_t entry_limit, uint64_t *entry_written, uint64_t *total_written)
{
  int r;
  const void *buff;
  size_t size;
  la_int64_t offset;

  for (;;) {
    r = archive_read_data_block(ar, &buff, &size, &offset);
    if (r == ARCHIVE_EOF)
      return (ARCHIVE_OK);
    if (r < ARCHIVE_OK)
      return (r);
    if (offset < 0 || (uint64_t)offset > entry_limit
        || (uint64_t)size > entry_limit - (uint64_t)offset
        || (uint64_t)size > KLYX_UNARCHIVE_MAX_ENTRY_BYTES - *entry_written
        || (uint64_t)size > KLYX_UNARCHIVE_MAX_TOTAL_BYTES - *total_written) {
      archive_set_error(aw, 0, "archive expansion limit exceeded");
      return (ARCHIVE_FATAL);
    }
    *entry_written += (uint64_t)size;
    *total_written += (uint64_t)size;
    r = archive_write_data_block(aw, buff, size, offset);
    if (r < ARCHIVE_OK) {
      fprintf(stderr, "%s\n", archive_error_string(aw));
      return (r);
    }
    progress.completedUnitCount += size;
  }
}

int extract(NSString* fileToExtract, NSString* extractionPath, NSProgress* progress)
{
    struct archive *a;
    struct archive *ext;
    struct archive_entry *entry;
    int flags;
    int r;

    /* Select which attributes we want to restore. */
    flags = ARCHIVE_EXTRACT_TIME;
    flags |= ARCHIVE_EXTRACT_PERM;
    flags |= ARCHIVE_EXTRACT_ACL;
    flags |= ARCHIVE_EXTRACT_FFLAGS;
    flags |= ARCHIVE_EXTRACT_SECURE_SYMLINKS;
    flags |= ARCHIVE_EXTRACT_SECURE_NODOTDOT;
    flags |= ARCHIVE_EXTRACT_SECURE_NOABSOLUTEPATHS;
    flags |= ARCHIVE_EXTRACT_SAFE_WRITES;

    // Calculate decompressed size
    a = archive_read_new();
    archive_read_support_format_zip(a);
    archive_read_support_filter_none(a);
    if ((r = archive_read_open_filename(a, fileToExtract.fileSystemRepresentation, 10240))) {
        archive_read_free(a);
        return 1;
    }
    uint64_t entries = 0;
    uint64_t expanded = 0;
    NSMutableSet<NSString *> *seenPaths = [NSMutableSet set];
    uint64_t tracked_path_bytes = 0;
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        const char *entry_path = archive_entry_pathname(entry);
        la_int64_t entry_size = archive_entry_size(entry);
        mode_t file_type = archive_entry_filetype(entry);
        if (++entries > KLYX_UNARCHIVE_MAX_ENTRIES
            || !klyx_safe_archive_path(entry_path)
            || archive_entry_symlink(entry) || archive_entry_hardlink(entry)
            || (file_type != AE_IFREG && file_type != AE_IFDIR)
            || entry_size < 0 || (uint64_t)entry_size > KLYX_UNARCHIVE_MAX_ENTRY_BYTES
            || (uint64_t)entry_size > KLYX_UNARCHIVE_MAX_TOTAL_BYTES - expanded) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        size_t path_length = strlen(entry_path);
        if (path_length > KLYX_UNARCHIVE_MAX_PATH_BYTES - tracked_path_bytes) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        tracked_path_bytes += path_length;
        NSString *normalizedPath = [[NSString stringWithUTF8String:entry_path] lowercaseString];
        if (!normalizedPath) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        if ([normalizedPath hasSuffix:@"/"])
            normalizedPath = [normalizedPath substringToIndex:normalizedPath.length - 1];
        if ([seenPaths containsObject:normalizedPath]) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        [seenPaths addObject:normalizedPath];
        expanded += (uint64_t)entry_size;
        progress.totalUnitCount += entry_size;
    }
    archive_read_close(a);
    archive_read_free(a);

    // Re-open the archive and extract
    a = archive_read_new();
    archive_read_support_format_zip(a);
    archive_read_support_filter_none(a);
    if ((r = archive_read_open_filename(a, fileToExtract.fileSystemRepresentation, 10240))) {
        archive_read_free(a);
        return 1;
    }
    ext = archive_write_disk_new();
    archive_write_disk_set_options(ext, flags);
    archive_write_disk_set_standard_lookup(ext);

    uint64_t total_written = 0;
    int extraction_failed = 0;
    NSMutableSet<NSString *> *extractedPaths = [NSMutableSet set];
    uint64_t extracted_path_bytes = 0;
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r == ARCHIVE_EOF)
            break;
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            extraction_failed = 1;
            break;
        }
        const char *entry_path = archive_entry_pathname(entry);
        la_int64_t entry_size = archive_entry_size(entry);
        mode_t file_type = archive_entry_filetype(entry);
        if (!klyx_safe_archive_path(entry_path) || archive_entry_symlink(entry)
            || archive_entry_hardlink(entry) || (file_type != AE_IFREG && file_type != AE_IFDIR)
            || entry_size < 0 || (uint64_t)entry_size > KLYX_UNARCHIVE_MAX_ENTRY_BYTES) {
            r = ARCHIVE_FATAL;
            extraction_failed = 1;
            break;
        }

        size_t path_length = strlen(entry_path);
        if (path_length > KLYX_UNARCHIVE_MAX_PATH_BYTES - extracted_path_bytes) {
            extraction_failed = 1; r = ARCHIVE_FATAL; break;
        }
        extracted_path_bytes += path_length;
        NSString *normalizedPath = [[NSString stringWithUTF8String:entry_path] lowercaseString];
        if (!normalizedPath) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }
        if ([normalizedPath hasSuffix:@"/"])
            normalizedPath = [normalizedPath substringToIndex:normalizedPath.length - 1];
        if ([extractedPaths containsObject:normalizedPath]) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }
        [extractedPaths addObject:normalizedPath];
                NSString* currentFile = [NSString stringWithUTF8String:entry_path];
        if (!currentFile) { extraction_failed = 1; r = ARCHIVE_FATAL; break; }
        NSString* fullOutputPath = [extractionPath stringByAppendingPathComponent:currentFile];
        //printf("extracting %@ to %@\n", currentFile, fullOutputPath);
        archive_entry_set_pathname(entry, fullOutputPath.fileSystemRepresentation);

        r = archive_write_header(ext, entry);
        if (r < ARCHIVE_OK) {
            fprintf(stderr, "%s\n", archive_error_string(ext));
            extraction_failed = 1;
            break;
        }
        if (archive_entry_size(entry) > 0) {
            uint64_t entry_written = 0;
            r = copy_data(a, ext, progress, (uint64_t)archive_entry_size(entry),
                          &entry_written, &total_written);
            if (r < ARCHIVE_OK) {
                fprintf(stderr, "%s\n", archive_error_string(ext));
                extraction_failed = 1;
                break;
            }
        }
        r = archive_write_finish_entry(ext);
        if (r < ARCHIVE_WARN) {
            fprintf(stderr, "%s\n", archive_error_string(ext));
            extraction_failed = 1;
            break;
        }
    }
    archive_read_close(a);
    archive_read_free(a);
    int result = extraction_failed || r != ARCHIVE_EOF ? 1 : 0;
    if (archive_write_close(ext) < ARCHIVE_WARN) result = 1;
    archive_write_free(ext);

    return result;
}
