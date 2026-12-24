require "rails/generators"
require "rails/generators/active_record"
require "state_graph"

module StateGraph
  module Generators
    # Generates a host-owned ActiveRecord migration for StateGraph::Checkpointers::Postgres.
    # Not required by lib/state_graph.rb; auto-discovered only when running `bin/rails generate state_graph:postgres`.
    class PostgresGenerator < Rails::Generators::Base
      include ActiveRecord::Generators::Migration

      class_option :table_name,
                   type: :string,
                   default: "state_graph_checkpoints",
                   desc: "Table name for StateGraph PostgreSQL checkpoints"

      def self.default_migration_version
        if defined?(ActiveRecord::Migration) && ActiveRecord::Migration.respond_to?(:current_version)
          ActiveRecord::Migration.current_version.to_s
        else
          "8.0"
        end
      end

      def self.render_migration(table_name: "state_graph_checkpoints", migration_version: default_migration_version)
        validated = StateGraph::Checkpointers::Postgres.validate_table_name!(table_name)
        slug = validated.tr(".", "_")
        class_name = "Create#{slug.split('_').map(&:capitalize).join}"
        table_expr = validated.include?(".") ? validated.inspect : ":#{validated}"
        index_name = StateGraph::Checkpointers::Postgres.index_name_for(validated)

        <<~RUBY
          class #{class_name} < ActiveRecord::Migration[#{migration_version}]
            def change
              create_table #{table_expr}, primary_key: :seq do |t|
                t.text :thread_id, null: false
                t.text :checkpoint_id, null: false
                t.text :parent_id
                t.text :node_name, null: false
                t.text :node_name_type, null: false
                t.text :next_node, null: false
                t.text :next_node_type, null: false
                t.jsonb :state, null: false
                t.jsonb :metadata, null: false, default: {}
                t.bigint :created_at_unix_ns, null: false
                t.timestamptz :created_at, null: false, default: -> { "NOW()" }
              end

              add_index #{table_expr}, [ :thread_id, :checkpoint_id ], unique: true
              add_index #{table_expr}, [ :thread_id, :seq ], order: { seq: :desc }, name: #{index_name.inspect}
            end
          end
        RUBY
      end

      def create_checkpoints_migration
        validated = StateGraph::Checkpointers::Postgres.validate_table_name!(options[:table_name])
        slug = validated.tr(".", "_")
        migration_name = "create_#{slug}"
        migrate_dir = respond_to?(:db_migrate_path, true) ? send(:db_migrate_path) : "db/migrate"

        if self.class.migration_exists?(migrate_dir, migration_name)
          raise Rails::Generators::Error, "Another migration is already named #{migration_name}"
        end

        number = self.class.next_migration_number(migrate_dir)
        create_file("#{migrate_dir}/#{number}_#{migration_name}.rb", self.class.render_migration(table_name: validated))
      end
    end
  end
end
