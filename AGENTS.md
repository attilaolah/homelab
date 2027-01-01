# Agent Guidance

- Every shell snippet longer than four lines in code (not documentation) must live in a separate `.sh` file.
- Use `nix` in documentation, but prefer `rom` over `nix` in interactive sessions.
- Always run commands via `direnv exec . …` (prefer `direnv` over `nix develop` so local-only environment variables from `.envrc` and `.env.local` are picked up).
  After modifying `.envrc` or `flake.nix`, reload the environment (`direnv reload`).
- Always write bare commands in documentation and when suggesting commands to human operators (e.g. `clan machines update …`, never wrapped in `direnv` or `nix develop`), since operators always run commands inside the `direnv` shell.
- `clan ssh <host> -c …` passes trailing arguments as `argv` to `exec` (not a shell string), always allocates a TTY, and swallows non-zero exit codes on key-based auth.
  Wrap shell expressions in `clan ssh <host> -c bash -c '…'`, or use direct `ssh` against the inventory IP when exit codes or piped stdin matter.
- Write Markdown prose with one sentence per line (no line length limit) for easier searching and review, and keep Markdown tables compact (`<!-- prettier-ignore -->` above tables).
- Documentation is a wiki under `docs/`: one topic per page (ideally under about 100 lines), a `Related:` line of links under the title, consistent headings (`## Procedure`, `## Verification`, `## Troubleshooting`), and relative links between pages.
  List every new page in `docs/index.md`; `tests/test_docs.py` (pytest) rejects broken links, missing anchors, and unlisted pages.
  Use underscores rather than dashes in file names (enforced repo-wide by the prek `deny-filename-pattern` hook, excluding `vars/`, `sops/`, `LICENSE-*`, and `sonar-project.properties`).

## Formatting and checks

- Format Nix files with alejandra.
- Format JSON, Markdown, and other supported text formats with Prettier.
- Lint Markdown files with markdownlint-cli2.
- Check shell files with shellcheck.
- Check GitHub Actions workflows with zizmor.
