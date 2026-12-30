# Unreleased

## Added

## Changed

## Fixed
- The message about existing tables names the database, and its commands name the environment when it is another one. In development, `db:schema:load` also loads the test database, and the message read as if the development database were in the way. Over a connection to a database that is not the configured one it has no commands: they would drop the configured one
