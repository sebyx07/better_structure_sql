# Overview

better_structure_sql is a Ruby gem for Rails apps that keep their database schema as SQL. It
replaces Rails' own structure dump, which calls the database's client program and changes with that
program's version, with one written in pure Ruby.

- What it does, and what it offers besides the dump: [`README.md`](../../README.md)
- What the product is for, and what is decided: [Direction](direction.md)
- How a dump is built, and where things live: [Architecture](../architecture.md)

It is a public gem on RubyGems, maintained by the developerz.ai agent under the policy in
[`.dz/maintainer/maintainer.yml`](../../.dz/maintainer/maintainer.yml).
