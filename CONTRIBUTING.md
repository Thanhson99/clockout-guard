# Contributing

Create a feature branch from the maintained base and use [Installation](docs/INSTALLATION.md) to set up Swift and Node. Follow [AGENTS.md](AGENTS.md) for local conventions. Keep presentation on the main actor, repository calls on the worker, and provider-specific DOM rules in the Base adapter. Update Vietnamese and English UI text together.

Write a focused [Conventional Commit](https://www.conventionalcommits.org/en/v1.0.0/) such as `feat: add overnight shift evaluation`. Run the tests in [README](README.md#testing) and document fixture, production and manual results separately. Regenerate the Xcode project when the Swift source layout changes. Use invented dates and punch times for fixtures.

Include the affected revision, macOS build, provider and sanitized outcomes in a report or pull request. For Guard changes include the activation mode and whether the request was simulated. Follow [Security](SECURITY.md) before sharing material publicly. The repository’s [proprietary terms](LICENSE) apply.
