# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build and Test Commands

```bash
# Install dependencies
bundle install

# Run all tests
bundle exec rake spec

# Run a single test file
bundle exec rspec spec/dynamic-active-model/database_spec.rb

# Run a specific test by line number
bundle exec rspec spec/dynamic-active-model/database_spec.rb:42

# Run the specs against another ActiveRecord version (CI runs Ruby 3.3-4.0 x 7.1-8.1;
# only Ruby 4.0 + 8.1 uses the default Gemfile.lock, the rest use gemfiles/ and, for the
# Rails gem, dynamic-active-model-rails/gemfiles/)
BUNDLE_GEMFILE=gemfiles/activerecord_7.1.gemfile bundle install
BUNDLE_GEMFILE=gemfiles/activerecord_7.1.gemfile bundle exec rspec

# Run the core specs against PostgreSQL or MySQL (default is SQLite). The drivers are
# in an optional Bundler group; DATABASE_HOST/PORT/USERNAME/PASSWORD locate the server.
bundle config set --local with databases && bundle install
docker run -d --rm --name dam-pg -e POSTGRES_PASSWORD=postgres -p 55432:5432 postgres:17
DATABASE_ADAPTER=postgresql DATABASE_PORT=55432 DATABASE_PASSWORD=postgres bundle exec rspec
docker run -d --rm --name dam-mysql -e MYSQL_ROOT_PASSWORD=root -p 3307:3306 mysql:8.4
DATABASE_ADAPTER=trilogy DATABASE_PORT=3307 DATABASE_PASSWORD=root bundle exec rspec

# Run linter
bundle exec rubocop

# Run linter with auto-fix
bundle exec rubocop -a
```

## Architecture Overview

Dynamic Active Model is a Ruby gem that automatically discovers database schemas and creates ActiveRecord models with relationships. It requires Ruby 3.3+ and ActiveRecord 7.1+ (the range CI tests; see `.github/workflows/ci.yml`).

### Core Components

**Explorer** (`lib/dynamic-active-model/explorer.rb`) - High-level entry point that orchestrates model creation and relationship building. Call `DynamicActiveModel::Explorer.explore(module, db_config)` for the simplest usage.

**Database** (`lib/dynamic-active-model/database.rb`) - Manages model creation with table filtering (blacklist/whitelist). Provides `skip_table`, `include_table`, and `update_model` methods for customization.

**Factory** (`lib/dynamic-active-model/factory.rb`) - Creates ActiveRecord model classes. Generates an abstract base class (`DynamicAbstractBase`) with its own database connection, keeping dynamic models isolated from the main `ActiveRecord::Base`.

**Associations** (`lib/dynamic-active-model/associations.rb`) - Automatically detects and creates relationships:
- `belongs_to` from foreign key columns, optional when the column is nullable and required when it's NOT NULL (opt-out: `optional_belongs_to: true` makes all of them optional)
- `has_many` / `has_one` based on unique index presence
- `has_and_belongs_to_many` for join tables (2 columns, both foreign keys, no primary key)

**ForeignKey** (`lib/dynamic-active-model/foreign_key.rb`) - Tracks foreign key columns and their relationship names. Default suffix is `_id` but can be customized via `ForeignKey.id_suffix=`.

**HasManyThrough** (`lib/dynamic-active-model/has_many_through.rb`) - Opt-in (`has_many_through: true`): finds join models (a primary key plus a unique index on exactly two belongs_to columns) and adds `has_many :through` both ways.

**ForeignKeyConstraints** (`lib/dynamic-active-model/foreign_key_constraints.rb`) - Opt-in (`foreign_key_constraints: true`): resolves the database's foreign key constraints to models. Associations then relates a constrained column through its constraint instead of by naming convention.

**Setup** (`lib/dynamic-active-model/setup.rb`) - DSL module for declarative configuration. Include in a module to get `connection_options`, `skip_tables`, `extensions_path`, and `create_models!` methods.

### Model Extension Pattern

Models can be extended via `.ext.rb` files based on table name (not model name):
```ruby
# users.ext.rb for the users table
update_model do
  def full_name
    "#{first_name} #{last_name}"
  end
end
```

### Rails Gem

`dynamic-active-model-rails/` is a separate gem in this repo (Railtie, lazy `<Name>DB` namespaces, reload and migration hooks). Its gemspec reads the core `VERSION`, so the two release in lockstep. It has its own Gemfile and specs, which boot a test Rails app in `spec/dummy`:

```bash
cd dynamic-active-model-rails && bundle install && bundle exec rspec
```

Rubocop runs from the repo root and covers both gems.

### CLI Tool

`bin/dynamic-db-explorer` - Interactive database exploration tool. Can also generate model files with `--create-class-files DIR`.

### Test Environment

Tests use SQLite by default, and also run against PostgreSQL and MySQL in CI (`DATABASE_ADAPTER`, via `spec/support/test_database.rb`). The shared schema is in `spec/support/db/schema.rb`; specs needing their own schema use `create_test_database(sql)` with SQL portable across all three. The shared context 'database' in `spec/spec_helper.rb` creates isolated modules for each test to avoid constant collision.

## Releases

Releases are automated by release-please (`.github/workflows/release.yml`). Conventional commits on `master` (`fix:` → patch, `feat:` → minor, `!`/`BREAKING CHANGE` → major) update an open release PR that bumps `lib/dynamic-active-model/version.rb`, `Gemfile.lock`, and `CHANGELOG.md`. Merging that PR tags `vX.Y.Z`, creates the GitHub release, and publishes both gems. Don't bump the version by hand.

## Code Commits

Format using angular formatting:
```
<type>(<scope>): <short summary>
```
- **type**: build|ci|docs|feat|fix|perf|refactor|test
- **scope**: The feature or component of the service we're working on
- **summary**: Summary in present tense. Not capitalized. No period at the end.

## Documentation Maintenance

When modifying the codebase, keep documentation in sync:
- **ARCHITECTURE.md** - Update when adding/removing classes, changing component relationships, or altering data flow patterns
- **README.md** - Update when adding new features, changing public APIs, or modifying usage examples
- **Code comments** - Update inline documentation when changing method signatures or behavior
