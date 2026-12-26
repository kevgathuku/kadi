# Issue tracker

Use Beads (`bd`) to track issues and specs. Run `bd prime` for the
current workflow.

- Find work with `bd ready` or `bd search "<query>"`.
- Read an issue or spec with `bd show <id>`.
- Publish a ticket with `bd create --title "<title>" --description "<body>" --type task`.
- Add a dependency with `bd dep add <issue> <blocker>`.
- Claim work with `bd update <id> --claim` and close it with `bd close <id>`.
