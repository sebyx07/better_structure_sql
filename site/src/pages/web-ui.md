---
title: Web UI
description: Browse, compare and download stored schema versions in the browser.
---

A mountable Rails engine for [schema versions](/schema-versions/). It only reads the table they are stored in.

```ruby config/routes.rb
Rails.application.routes.draw do
  mount BetterStructureSql::Engine, at: '/schema'
end
```

## Pages

| Page | Shows |
|---|---|
| List | Every stored version, newest first |
| Version | Its details and the SQL, with downloads as text or, for a directory, as a ZIP |
| Compare | What changed between two versions, object by object. Changes that can lose data or open access to rows come first |
| History | The versions in which one object was added, changed or removed |

Very large versions are offered as a download instead of being shown or compared.

## Who may see it

The pages show your whole schema, so they are closed by default. In development and test they are open. Everywhere else each request gets `403 Forbidden` until you say who may enter, in one of two ways.

**Check in the engine.** The block runs before every request, in every environment:

```ruby config/initializers/better_structure_sql.rb
BetterStructureSql::Engine.authenticate_with do |controller|
  controller.request.env['warden']&.user&.admin?
end
```

**Check in the routes.** Restrict the mount yourself, here with Devise:

```ruby config/routes.rb
Rails.application.routes.draw do
  authenticate :user, ->(user) { user.admin? } do
    mount BetterStructureSql::Engine, at: '/schema'
  end
end
```

Then tell the engine that you did:

```ruby config/initializers/better_structure_sql.rb
BetterStructureSql::Engine.authentication_handled_by_routes!
```

> [!WARNING]
> `authentication_handled_by_routes!` only switches the engine's own block off. Without a restriction around the mount, the pages are public.

The engine's controllers do not inherit from your `ApplicationController`, so helpers such as `current_user` are not available in the block. Read the user from `controller.request` as above.

## Behind a strict security policy

The pages load nothing from other hosts. Their style and script are inline, with a nonce, and the engine sends its own content security policy. Responses are marked `no-store`.
