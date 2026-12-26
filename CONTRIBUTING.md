# Contributing to LumenStep

Bug reports, ideas and pull requests are welcome. LumenStep is experimental and has one maintainer, so reviews can take a while and not every change will fit.

## Report a problem or suggest something

[Open an issue](https://github.com/NickHirras/lumenstep-desktop/issues/new/choose). Issues are public. Remove names, paths and account details from logs and screenshots first.

Report a security problem [privately](SECURITY.md), never in an issue.

## Send a change

For anything larger than a small fix, open an issue first so we can agree on the approach before you spend time on it.

1. Fork the repository on GitHub and clone your fork.
2. Create a branch from `main`.
3. Make one focused change. Add or update tests and docs with it.
4. Run the checks for the part you touched and `git diff --check`.
5. Push the branch to your fork and open a pull request against `main`. Leave **Allow edits by maintainers** on.

Only the maintainer can merge. GitHub waits for the maintainer to approve a run before it builds a pull request from a fork, so checks do not start right away.

[AGENTS.md](AGENTS.md) describes the architecture and lists the checks for each part. It is written for people and coding agents alike. Its *Local workflow* section covers the maintainer's own computer. Follow the steps above instead. Changes to anything people see or use follow the [Human Interface Guidelines](docs/hig/README.md). Include before and after screenshots with sample data.

You are responsible for what you submit, whichever tools you used to write it. Understand it, test it and say what you could not test.

## Licensing

You keep the copyright in your contribution. By submitting it you confirm that you have the right to do so and license it under the terms of the component it changes, as set out in [LICENSE](LICENSE). In short, that is GPL-2.0-or-later for the desktop and its apps, and LGPL-2.1-or-later for `theme/` and `kit/`, with the exceptions listed there.

Give new source files an `SPDX-License-Identifier` line. If you bring in code, images, sounds or fonts from elsewhere, say where they come from, keep their notices and add them to [LICENSING.md](LICENSING.md).
