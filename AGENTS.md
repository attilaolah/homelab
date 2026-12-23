# Agent Guidance

- Every shell snippet longer than four lines must live in a separate `.sh` file.
- Use `nix` in documentation, but prefer `rom` over `nix` in interactive sessions.
- Always run commands via `direnv exec . …` (prefer `direnv` over `nix develop` so local-only environment variables from
  `.envrc` and `.env.local` are picked up). After modifying `.envrc` or `flake.nix`, reload the environment
  (`direnv reload`).
- Always write bare commands in documentation and when suggesting commands to human operators (e.g.
  `clan machines update …`, never wrapped in `direnv` or `nix develop`), since operators always run commands inside the
  `direnv` shell.

## Formatting and checks

- Format Nix files with alejandra.
- Format JSON, Markdown, and other supported text formats with Prettier.
- Check shell files with shellcheck.
- Check GitHub Actions workflows with zizmor.
