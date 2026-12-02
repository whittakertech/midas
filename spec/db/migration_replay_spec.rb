# frozen_string_literal: true

require 'rails_helper'

# Replays the engine's migrations against a throwaway database to catch the
# class of bug the committed dummy schema hides (rails_helper boots from
# spec/dummy/db/schema.rb and never replays db/migrate). Runs in the normal
# RSpec step, so every CI cell exercises it.
#
# Defaults to an in-memory SQLite database. Set MIDAS_REPLAY_DATABASE_URL to
# replay against PostgreSQL instead (the database must exist and be empty).
RSpec.describe 'Engine migration replay' do # rubocop:disable RSpec/DescribeClass
  let(:replay_class) do
    Class.new(ActiveRecord::Base) do # rubocop:disable Rails/ApplicationRecord
      self.abstract_class = true

      def self.name = 'MidasMigrationReplay'
    end
  end
  let(:replay_config) do
    ENV.fetch('MIDAS_REPLAY_DATABASE_URL', nil) || { adapter: 'sqlite3', database: ':memory:' }
  end
  let(:files) { Dir[WhittakerTech::Midas::Engine.root.join('db/migrate/*.rb').to_s].sort }
  let(:rename_file) { files.find { |f| f.include?('rename_wt_midas_coins_to_midas_coins') } }
  let(:conn) { replay_class.connection_pool.checkout }

  before { replay_class.establish_connection(replay_config) }

  after do
    conn.tables.each { |t| conn.drop_table(t, force: :cascade) }
    replay_class.connection_pool.checkin(conn)
    replay_class.remove_connection
  end

  def run_migration(file)
    load file
    File.basename(file, '.rb').sub(/\A\d+_/, '').camelize.constantize.new.exec_migration(conn, :up)
  end

  def seed_legacy_table
    conn.create_table :wt_midas_coins do |t|
      t.references :resource, polymorphic: true, null: false, index: { name: 'index_wt_midas_coins_on_resource' }
      t.string :resource_role, null: false
      t.string :currency_code, null: false
      t.bigint :currency_minor, null: false
      t.index %i[resource_id resource_type resource_role], unique: true,
                                                           name: 'index_wt_midas_coins_on_resource_and_role'
    end
  end

  it 'migrates an empty database from scratch' do
    expect { files.each { |f| run_migration(f) } }.not_to raise_error
  end

  it 'leaves the role index on a fresh install' do
    files.each { |f| run_migration(f) }
    expect(conn.indexes(:midas_coins).map(&:name)).to include('index_midas_coins_on_resource_and_role')
  end

  it 'renames a legacy wt_midas_coins table and its indexes' do
    seed_legacy_table
    run_migration(rename_file)

    expect(conn.table_exists?(:wt_midas_coins)).to be false
    expect(conn.indexes(:midas_coins).map(&:name)).to include(
      'index_midas_coins_on_resource_and_role', 'index_midas_coins_on_resource'
    )
  end

  it 'tolerates a legacy table whose indexes were already renamed' do
    seed_legacy_table
    conn.rename_index(:wt_midas_coins, 'index_wt_midas_coins_on_resource', 'index_midas_coins_on_resource')

    expect { run_migration(rename_file) }.not_to raise_error
  end
end
