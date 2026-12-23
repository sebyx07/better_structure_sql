# Web UI

A mountable Rails engine that lists stored [schema versions](../schema_versions.md), shows one, compares two, follows one object through all of them, and offers downloads. It reads the `better_structure_sql_schema_versions` table and nothing else. Set up the table and store a version first: [Schema versions](../schema_versions.md#setup).

## Mount

```ruby
# config/routes.rb
mount BetterStructureSql::Engine, at: '/schema_versions'
```

| Route (relative to the mount point) | Action |
|---|---|
| `/` and `/schema_versions` | List, newest first, paginated with `?page=N` |
| `/schema_versions/:id` | Metadata and, for content up to the display limit, the schema text |
| `/schema_versions/compare?from=3&to=5` | What changed between two versions, object by object. Without `to`: the latest version. Without `from`: the version before it |
| `/schema_versions/history?name=users` | The versions in which one object was added, changed or removed. `object_type=table` tells objects of the same name apart |
| `/schema_versions/:id/raw` | Schema text as a `text/plain` attachment |
| `/schema_versions/:id/download` | ZIP for a multi-file version with an archive, otherwise the schema file |

Mounted at `/schema_versions`, the list is at `/schema_versions` and a version at `/schema_versions/schema_versions/5`. Mount at `/better_structure_sql` if you prefer `/better_structure_sql/schema_versions/5`.

## The page of a version

The schema with line numbers and SQL colours, an outline of its tables, views, functions and other objects with a filter, and buttons to copy the text and wrap long lines. An outline entry jumps to its object, and `#L120` at the end of the address opens that line, so you can send someone a link to it. The object you jumped to has a link to its history. Light and dark follow the system. Without JavaScript the page shows the plain text.

## Compare and history

Both pages match objects by name, not by line, as [`db:schema:diff`](../schema_versions.md#comparing-versions) does: an object that only moved is not a change. A change that is known to cost something carries a label:

| Label | Examples |
|---|---|
| destructive | A dropped table or column, a type change that can lose data, a column that becomes `NOT NULL` |
| security | A changed or dropped policy, row level security switched off |

No label means nothing is known, not that a change is safe. A renamed table or column shows as a drop and an addition: a dump cannot tell the two apart.

Two versions larger than the compare limit together, and a Ruby and an SQL version, are not compared; the page says so. The history page searches the newest versions: 100 at most, and no more than fit into the same limit together. A version larger than the limit on its own is skipped, and the page says so: a change that the next version took back is not listed then. `rails "db:schema:history[NAME]"` searches all of them. A version whose text does not match its hash is named as damaged, and the history leaves it out. One process compares one pair at a time; a second request meanwhile gets `429 Too Many Requests`.

Size limits (inline display, comparison, streaming, page size) are constants at the top of [`schema_versions_controller.rb`](../../app/controllers/better_structure_sql/schema_versions_controller.rb).

## Access control

The UI exposes the full database schema, so it **fails closed**. In development and test it is open. In every other environment each request gets `403 Forbidden` until the application declares one of these in `config/initializers/better_structure_sql.rb`:

**1. A check that runs in the engine**

```ruby
BetterStructureSql::Engine.authenticate_with do |controller|
  controller.request.env['warden']&.user&.admin?
end
```

The block receives the controller and runs in every environment, development and test included. A truthy return allows the request; a falsy return answers `403 Forbidden`, unless the block already rendered or redirected.

**2. The routes already restrict access**

```ruby
# config/initializers/better_structure_sql.rb
BetterStructureSql::Engine.authentication_handled_by_routes!

# config/routes.rb: Devise
authenticate :user, ->(user) { user.admin? } do
  mount BetterStructureSql::Engine, at: '/schema_versions'
end

# config/routes.rb: a constraint class
class AdminConstraint
  def matches?(request)
    request.env['warden']&.user&.admin?
  end
end

constraints AdminConstraint.new do
  mount BetterStructureSql::Engine, at: '/schema_versions'
end
```

`authentication_handled_by_routes!` only tells the engine not to block; the route constraint is what protects the UI. Declaring it without a constraint leaves the UI public.

**3. Override the hook**

```ruby
# config/initializers/better_structure_sql.rb
Rails.application.config.to_prepare do
  BetterStructureSql::ApplicationController.class_eval do
    private

    def authenticate_access!
      head :unauthorized unless current_user&.admin?
    end
  end
end
```

Overriding `authenticate_access!` replaces the engine's check, so no other declaration is needed. Adding a separate `before_action` instead does not: the engine's own check still runs and still answers `403` unless you also call `authenticate_with` or `authentication_handled_by_routes!`.

`BetterStructureSql::ApplicationController` inherits from `ActionController::Base`, not from your `ApplicationController`: helpers such as `current_user` exist only if you include them.

## Behaviour

- No external assets and no asset pipeline: styles and script are part of the page.
- Every response past the access check carries this header, with a new nonce each time:

  ```
  Content-Security-Policy: default-src 'self'; script-src 'self' 'nonce-…'; style-src 'self' 'nonce-…'; form-action 'self'; frame-ancestors 'self'; object-src 'none'; base-uri 'none'
  ```

  It replaces the policy of your application on these pages, takes nothing over from it (`report-uri` included), and is enforced even if yours only reports.
- Before the versions table exists, every page answers `503` with the commands that create it.
- Schema content is rendered escaped. The same responses carry `Cache-Control: no-store`.
- The list loads metadata only, the detail page also the text up to the display limit; `content` and `zip_archive` are read by the actions that send them.
- A ZIP is validated (file count, uncompressed size, every file readable) before it is sent.
- Ids are numeric; a missing id answers `404` with a plain-text body.
- Text downloads are `text/plain; charset=utf-8` attachments. `download` names them `schema_version_<id>.sql` or `.rb`, `raw` `schema_version_<id>_sql.txt` or `_rb.txt`.

## Try it locally

```bash
bin/setup
bin/dev    # http://127.0.0.1:3000/better_structure_sql/schema_versions
```

`bin/dev` boots the PostgreSQL integration app in `integration/`, seeded with sample versions.
