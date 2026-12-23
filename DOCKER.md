# Docker

Runs an integration app and its database in containers, for a machine with nothing but Docker.
With Ruby on the host, `bin/setup` and then `bin/dev` are faster and give the same UI.

| | PostgreSQL ([`integration/`](integration/)) | MySQL ([`integration_mysql/`](integration_mysql/)) |
|---|---|---|
| Start | `docker compose up` | `docker compose -f docker-compose.mysql.yml up` |
| Web UI | <http://127.0.0.1:3000/better_structure_sql/schema_versions> | <http://127.0.0.1:3001/better_structure_sql/schema_versions> |
| Services | `postgres`, `web` | `mysql`, `web_mysql` |
| Database from the host | no | `127.0.0.1:3306`, `root` / `password` |

Every start creates the database, loads the app's committed dump with the gem's own loader and runs pending migrations.
The first one also installs the gems, which takes a few minutes. There is no image to build: the compose files use the
official Ruby and database images. The checkout is mounted, so changes to the gem and the apps are live.

**The data does not survive a restart of the database container.** Both databases live in memory (tmpfs) with crash
safety off, because they only serve development and tests, and DDL is what this gem does all day: it runs several times
faster that way. What you want to keep belongs in a migration or in `integration/db/seeds.rb`. Schema versions stored
through the UI are lost as well.

## Commands

For MySQL, add `-f docker-compose.mysql.yml` and use the service `web_mysql`.

```bash
docker compose up -d                                      # in the background
docker compose logs -f web                                # Rails logs
docker compose restart web                                # after changing an initializer or a Gemfile
docker compose exec web bin/rails db:schema:dump_better   # any Rails command
docker compose exec web bin/rails bss:round_trip          # dump, load, dump again, compare
docker compose restart postgres                           # an empty database; web restarts and fills it
docker compose down                                       # stop; the installed gems stay
docker compose down -v                                    # stop and delete the installed gems
```

Only the database, without Ruby in Docker: `docker compose -f docker-compose.mysql.yml up mysql`.

The gem's test suite runs on the host with `bin/check`, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Settings

| Variable | Default | Meaning |
|---|---|---|
| `PORT` | `3000`, MySQL `3001` | Port of the web UI on the host |
| `MYSQL_PORT` | `3306` | Port of MySQL on the host |
| `USER_ID`, `GROUP_ID` | `1000` | Who owns files the app writes to the checkout: set them if `id -u` and `id -g` differ |

All ports are bound to 127.0.0.1.

## Troubleshooting

- **A port is in use**: `bin/dev` may be running (`bin/stop`), or choose another, `PORT=3005 docker compose up`.
- **`web` stops during the start**: `docker compose logs web` names the failed command. Fix it and start again.
- **"Permission denied" in the checkout or in `/usr/local/bundle`**: the containers run as another user than you. Run
  `docker compose down -v`, then start with `USER_ID=$(id -u) GROUP_ID=$(id -g) docker compose up`.
