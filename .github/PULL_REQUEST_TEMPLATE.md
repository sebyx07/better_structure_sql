## What and why

<!-- One or two sentences. Link issues: Fixes #123 -->

## Changes

-

## Checklist

- [ ] `bin/check` passes (tests and linters, the same gate CI runs)
- [ ] Changed behaviour has specs; an adapter change has specs for that adapter
- [ ] Dump output stays deterministic: every introspected list is ordered
- [ ] Generated SQL loads back into the database that produced it
- [ ] Values reach catalog queries through `connection.quote`, names reach generated SQL through `quote_identifier`
- [ ] User-visible changes have a line in `docs/changelog/unreleased.md`; a major one ([versioning](https://github.com/sebyx07/better_structure_sql/blob/main/docs/versioning.md)) has the owner's decision
- [ ] `README.md`, `docs/` and `llms.txt` updated if options, tasks or output changed

Keep the pull request a draft until it is ready: the maintainer agent reviews it, and a maintainer merges it once CI is green and every comment is resolved.
