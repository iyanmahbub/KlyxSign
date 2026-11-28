# Vendored CI scripts

These two files came from the upstream sandbox project and lived at
the vendored `.github/workflows/` folder. They are kept because they document how
the vendored tree is built upstream, but they are **not** workflows of this
repository.

They were moved here for one reason: a `.github/workflows/` directory inside a
subfolder is a structural hazard. GitHub reads only the repository root, so these
never ran — but anything scanning the tree for workflows (a linter, a fork, a
contributor's script, a future maintainer) finds two YAML files that look runnable
and are not. A path that says `Tools/ci/` cannot be mistaken for something the
Actions runner will pick up.

They are not executed by this project's CI. `Engines/` stays vendored verbatim, so
anyone who needs to run them can.

| File | Upstream purpose |
|---|---|
| `vendor-build.yml` | Builds the sandbox app upstream |
| `vendor-update-source.yml` | Regenerates the upstream AltStore source JSON |
