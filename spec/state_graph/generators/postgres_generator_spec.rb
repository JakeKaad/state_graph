require "spec_helper"
require "rubygems"

unless defined?(Rails::Generators::Base)
  module Rails
    module Generators
      class Error < StandardError; end

      class Base
        attr_reader :options, :created_files

        def self.class_option(*_args); end

        def initialize(args = [], options = {}, _config = {})
          @args = args
          @options = options
          @created_files = []
        end

        def create_file(path, content)
          @created_files << [ path, content ]
        end
      end
    end
  end

  $LOADED_FEATURES << "rails/generators"
end

unless defined?(ActiveRecord::Generators::Migration)
  module ActiveRecord
    module Generators
      module Migration
        module ClassMethods
          def migration_exists?(dir, name)
            @existing_migrations&.include?("#{dir}:#{name}") || false
          end

          def next_migration_number(_dir)
            "20261224150000"
          end
        end

        def self.included(base)
          base.extend(ClassMethods)
        end
      end
    end
  end

  $LOADED_FEATURES << "rails/generators/active_record"
end

require_relative "../../../lib/generators/state_graph/postgres/postgres_generator"

RSpec.describe StateGraph::Generators::PostgresGenerator do
  let(:gem_root) { File.expand_path("../../..", __dir__) }

  before { described_class.instance_variable_set(:@existing_migrations, []) }

  it "generates a reversible ActiveRecord migration with seq PK, jsonb, and indexes" do
    generator = described_class.new([], table_name: "state_graph_checkpoints")
    generator.create_checkpoints_migration
    path, content = generator.created_files.first

    expect(path).to eq("db/migrate/20261224150000_create_state_graph_checkpoints.rb")
    expect(content).to include("create_table :state_graph_checkpoints, primary_key: :seq")
    expect(content).to include("add_index :state_graph_checkpoints, [ :thread_id, :checkpoint_id ], unique: true")
    expect(content).to include("order: { seq: :desc }, name: \"idx_state_graph_checkpoints_thread_seq\"")
  end

  it "includes schema name in migration filename and caps index names at 63 bytes" do
    generator = described_class.new([], table_name: "tenant_a.sg_checkpoints")
    generator.create_checkpoints_migration
    path, content = generator.created_files.first
    long_sql = described_class.render_migration(table_name: "public.#{'very_long_table_name_' * 3}end")

    expect(path).to eq("db/migrate/20261224150000_create_tenant_a_sg_checkpoints.rb")
    expect(content).to include("class CreateTenantASgCheckpoints", "create_table \"tenant_a.sg_checkpoints\"")
    expect(long_sql.match(/name: "([^"]+)"/)[1].bytesize).to be <= 63
  end

  it "supports custom schema-qualified table names and rejects unsafe identifiers" do
    content = described_class.render_migration(table_name: "analytics.sg_checkpoints", migration_version: "8.1")

    expect(content).to include("ActiveRecord::Migration[8.1]", "create_table \"analytics.sg_checkpoints\"")
    expect { described_class.render_migration(table_name: "x; DROP TABLE users") }
      .to raise_error(StateGraph::ConfigurationError, /table_name/)
  end

  it "raises Rails::Generators::Error when a matching migration already exists" do
    described_class.instance_variable_set(:@existing_migrations, [ "db/migrate:create_state_graph_checkpoints" ])
    generator = described_class.new([], table_name: "state_graph_checkpoints")

    expect { generator.create_checkpoints_migration }
      .to raise_error(Rails::Generators::Error, /Another migration is already named/)
  end

  it "ships in gemspec.files without being required by state_graph runtime" do
    gemspec = Gem::Specification.load(File.join(gem_root, "state_graph.gemspec"))

    expect(gemspec.files).to include("lib/generators/state_graph/postgres/postgres_generator.rb")
    expect(gemspec.runtime_dependencies).to be_empty
  end
end
