# frozen_string_literal: true

module DynamicActiveModel
  # The Associations class is responsible for automatically detecting and setting up
  # ActiveRecord relationships between models based on database schema analysis.
  # It supports the following relationship types:
  # - belongs_to
  # - has_many
  # - has_one (automatically detected from unique constraints)
  # - has_and_belongs_to_many (automatically detected from join tables)
  #
  # @example Basic Usage
  #   db = DynamicActiveModel::Database.new(DB, database_config)
  #   db.create_models!
  #   associations = DynamicActiveModel::Associations.new(db)
  #   associations.build!
  #
  # @example Custom Foreign Key
  #   associations.add_foreign_key('users', 'manager_id', 'manager')
  class Associations
    # @return [Database] The database instance containing the models
    attr_reader :database

    # @return [Hash] Mapping of table names to their indexes
    attr_reader :table_indexes

    # @return [Array] List of detected join tables
    attr_reader :join_tables

    # Initializes a new Associations instance
    # @param database [Database] The database instance containing the models
    def initialize(database)
      @database = database
      @table_indexes = {}
      @join_tables = []
      @foreign_keys = {}
      database.models.each do |model|
        @foreign_keys[model.table_name] = ForeignKey.new(model)
        # through the schema cache, so a Rails schema cache dump spares one query per table
        @table_indexes[model.table_name] = model.connection.schema_cache.indexes(model.table_name)
        @join_tables << model if join_table?(model)
      end
    end

    # Adds a custom foreign key relationship
    # @param table_name [String] Name of the table with the foreign key
    # @param foreign_key [String] Name of the foreign key column
    # @param relationship_name [String, nil] Custom name for the relationship
    # @raise [ModelNotFound] If no model exists for the table
    def add_foreign_key(table_name, foreign_key, relationship_name = nil)
      @foreign_keys
        .fetch(table_name.to_s) { raise ModelNotFound, "no model found for table #{table_name}" }
        .add(foreign_key, relationship_name)
    end

    # Relates columns through the database's foreign key constraints as well as by
    # naming convention. A column with a constraint follows the constraint.
    # @return [void]
    def use_foreign_key_constraints!
      @constraints = ForeignKeyConstraints.new(@database)
    end

    # Also adds has_many :through associations across join models (see HasManyThrough)
    # @return [void]
    def use_has_many_through!
      @has_many_through = true
    end

    # Makes every belongs_to optional, including those on NOT NULL foreign keys, so saving
    # a record doesn't validate that its parent exists (or query for it). For tools that
    # write rows whose parents may be missing, such as data repair scripts.
    # @return [void]
    def use_optional_belongs_to!
      @optional_belongs_to = true
    end

    # Builds all relationships between models based on foreign keys and constraints
    # This method:
    # 1. Maps foreign keys to their corresponding models
    # 2. Adds belongs_to relationships
    # 3. Adds has_many or has_one relationships based on unique constraints
    # 4. Sets up has_and_belongs_to_many relationships for join tables
    # @return [void]
    def build!
      foreign_key_to_models = create_foreign_key_to_model_map

      @database.models.each do |model|
        model.column_names.each { |column_name| add_column_relationships(model, column_name, foreign_key_to_models) }
      end

      @join_tables.each do |join_table_model|
        models = join_table_model.column_names.map do |column_name|
          foreign_key_to_models.dig(column_name.downcase, 0, 0)
        end.compact
        add_has_and_belongs_to_many(join_table_model, models) if models.size == 2
      end

      HasManyThrough.new(@database.models, table_indexes).build! if @has_many_through
    end

    private

    # Relates a column through its foreign key constraint when it has one (and
    # constraints are in use), otherwise by naming convention
    # @param model [Class] The model with the column
    # @param column_name [String]
    # @param foreign_key_to_models [Hash] See #create_foreign_key_to_model_map
    def add_column_relationships(model, column_name, foreign_key_to_models)
      constraint = @constraints&.find(model, column_name)
      return add_constraint_relationships(constraint) if constraint

      foreign_key_to_models.fetch(column_name.downcase, []).each do |foreign_model, relationship_name|
        next if foreign_model == model

        add_relationships(relationship_name, model, foreign_model, column_name)
      end
    end

    # Adds the relationships a foreign key constraint describes; unlike the naming
    # convention, these may reference the same model (employees.manager_id)
    # @param constraint [ForeignKeyConstraints::Constraint]
    def add_constraint_relationships(constraint)
      add_relationships(constraint.relationship_name, constraint.model, constraint.referenced_model,
                        constraint.column, constraint.primary_key)
    end

    # Adds has_and_belongs_to_many relationships between two models
    # @param join_table_model [Class] The join table model
    # @param models [Array<Class>] The two models to be related
    def add_has_and_belongs_to_many(join_table_model, models)
      model1, model2 = *models
      model1.has_and_belongs_to_many model2.table_name.pluralize.to_sym, join_table: join_table_model.table_name,
                                                                         class_name: model2.name
      model2.has_and_belongs_to_many model1.table_name.pluralize.to_sym, join_table: join_table_model.table_name,
                                                                         class_name: model1.name
    end

    # Adds appropriate relationships between two models
    # @param relationship_name [String] Name of the relationship
    # @param model [Class] The model with the foreign key
    # @param belongs_to_model [Class] The model being referenced
    # @param foreign_key [String] The foreign key column name
    # @param primary_key [String] The referenced column, normally the primary key
    def add_relationships(relationship_name, model, belongs_to_model, foreign_key,
                          primary_key = belongs_to_model.primary_key)
      add_belongs_to(relationship_name, model, belongs_to_model, foreign_key, primary_key)
      if unique_index?(model, foreign_key)
        add_has_one(relationship_name, belongs_to_model, model, foreign_key, primary_key)
      else
        add_has_many(relationship_name, belongs_to_model, model, foreign_key, primary_key)
      end
    end

    # Adds a belongs_to relationship to a model
    # @param relationship_name [String] Name of the relationship
    # @param model [Class] The model with the foreign key
    # @param belongs_to_model [Class] The model being referenced
    # @param foreign_key [String] The foreign key column name
    # @param primary_key [String] The referenced column
    def add_belongs_to(relationship_name, model, belongs_to_model, foreign_key, primary_key)
      model.belongs_to(
        relationship_name.singularize.to_sym,
        class_name: belongs_to_model.name,
        foreign_key: foreign_key,
        primary_key: primary_key,
        optional: optional_belongs_to?(model, foreign_key)
      )
    end

    # Whether a belongs_to is optional: always with use_optional_belongs_to!, otherwise
    # only when its foreign key column is nullable.
    # @param model [Class]
    # @param column_name [String]
    # @return [Boolean]
    def optional_belongs_to?(model, column_name)
      @optional_belongs_to || nullable_column?(model, column_name)
    end

    # A nullable foreign key makes the belongs_to optional; NOT NULL makes it required,
    # whatever belongs_to_required_by_default is set to.
    # @param model [Class]
    # @param column_name [String]
    # @return [Boolean]
    def nullable_column?(model, column_name)
      model.columns_hash.fetch(column_name.to_s).null
    end

    # Adds a has_many relationship to a model
    # @param relationship_name [String] Name of the relationship
    # @param model [Class] The referenced (parent) model that gets the association
    # @param has_many_model [Class] The model with the foreign key
    # @param foreign_key [String] The foreign key column name
    # @param primary_key [String] The referenced column on the parent model
    def add_has_many(relationship_name, model, has_many_model, foreign_key, primary_key)
      model.has_many(
        generate_has_many_association_name(relationship_name, model, has_many_model),
        class_name: has_many_model.name,
        foreign_key: foreign_key,
        primary_key: primary_key
      )
    end

    # Adds a has_one relationship to a model
    # @param relationship_name [String] Name of the relationship
    # @param model [Class] The referenced (parent) model that gets the association
    # @param has_one_model [Class] The model with the foreign key
    # @param foreign_key [String] The foreign key column name
    # @param primary_key [String] The referenced column on the parent model
    def add_has_one(relationship_name, model, has_one_model, foreign_key, primary_key)
      model.has_one(
        generate_has_one_association_name(relationship_name, model, has_one_model),
        class_name: has_one_model.name,
        foreign_key: foreign_key,
        primary_key: primary_key
      )
    end

    # Creates a mapping of foreign key column names to their corresponding models
    # @return [Hash] Mapping of foreign key names to model and relationship name pairs
    def create_foreign_key_to_model_map
      @foreign_keys.values.each_with_object({}) do |foreign_key, hsh|
        foreign_key.keys.each do |key, relationship_name| # rubocop:disable Style/HashEachMethods
          hsh[key.downcase] ||= []
          hsh[key.downcase] << [foreign_key.model, relationship_name]
        end
      end
    end

    # Generates an appropriate name for a has_many association
    # @param relationship_name [String] Original relationship name
    # @param model [Class] The referenced (parent) model that gets the association
    # @param has_many_model [Class] The model with the foreign key
    # @return [Symbol] The generated association name
    def generate_has_many_association_name(relationship_name, model, has_many_model)
      name =
        if relationship_name == model.table_name.underscore
          has_many_model.table_name
        else
          "#{relationship_name}_#{has_many_model.table_name}"
        end
      name.underscore.pluralize.to_sym
    end

    # Generates an appropriate name for a has_one association
    # @param relationship_name [String] Original relationship name
    # @param model [Class] The referenced (parent) model that gets the association
    # @param has_one_model [Class] The model with the foreign key
    # @return [Symbol] The generated association name
    def generate_has_one_association_name(relationship_name, model, has_one_model)
      name =
        if relationship_name == model.table_name.underscore
          has_one_model.table_name
        else
          relationship_name
        end
      name.underscore.singularize.to_sym
    end

    # Checks if a foreign key column has a unique index
    # @param model [Class] The model to check
    # @param foreign_key [String] The foreign key column name
    # @return [Boolean] Whether the foreign key has a unique index
    def unique_index?(model, foreign_key)
      indexes = table_indexes[model.table_name]
      indexes.any? do |index|
        index.unique &&
          index.columns.size == 1 &&
          index.columns.first == foreign_key
      end
    end

    # Detects if a model represents a join table for has_and_belongs_to_many
    # @param model [Class] The model to check
    # @return [Boolean] Whether the model is a join table
    def join_table?(model)
      model.primary_key.nil? &&
        model.columns.size == 2 &&
        model.columns.all? { |column| column.name.end_with?(ForeignKey.id_suffix) }
    end
  end
end
