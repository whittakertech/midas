# frozen_string_literal: true

require 'rails_helper'
require_relative '../../db/migrate/20261211000000_add_owner_role_to_midas_ledger_accounts'

RSpec.describe AddOwnerRoleToMidasLedgerAccounts do
  let(:connection) { ActiveRecord::Base.connection }
  let(:table) { WhittakerTech::Midas.table_name('ledger_accounts') }
  let(:account_class) { WhittakerTech::Midas::Ledger::Account }
  let(:migration) { described_class.new }

  # Runs inside the example's transaction (SQLite and PostgreSQL both have
  # transactional DDL), so the schema is restored after each example.
  before do
    ActiveRecord::Migration.suppress_messages { migration.migrate(:down) }
    account_class.reset_column_information
  end

  after { account_class.reset_column_information }

  # Raw insert, so the rows look like ones written before the migration.
  def legacy_insert(**attrs)
    now = Time.current.utc.strftime('%Y-%m-%d %H:%M:%S')
    row = { owner_type: nil, owner_id: nil, slug: nil, currency_code: 'USD', created_at: now, updated_at: now }
    row = row.merge(attrs)
    values = row.values.map { |value| connection.quote(value) }
    connection.execute("INSERT INTO #{connection.quote_table_name(table)} (#{row.keys.join(', ')}) " \
                       "VALUES (#{values.join(', ')})")
  end

  def migrate_up
    ActiveRecord::Migration.suppress_messages { migration.migrate(:up) }
    account_class.reset_column_information
  end

  it 'starts from the legacy schema (no owner_role, old unique index)' do
    expect(connection.column_exists?(table, :owner_role)).to be(false)
    expect(connection.index_exists?(table, nil, name: described_class::OLD_INDEX)).to be(true)
  end

  it 'adds owner_role as a nullable string(64)' do
    migrate_up

    column = connection.columns(table).find { |c| c.name == 'owner_role' }
    expect(column).to have_attributes(limit: 64, null: true)
  end

  it 'swaps the unique index to (owner_type, owner_id, owner_role, currency_code)' do
    migrate_up

    expect(connection.index_exists?(table, nil, name: described_class::OLD_INDEX)).to be(false)
    index = connection.indexes(table).find { |i| i.name == described_class::NEW_INDEX }
    expect(index.columns).to eq(%w[owner_type owner_id owner_role currency_code])
    expect(index.unique).to be(true)
  end

  it 'keeps the partial (slug, currency_code) index for system accounts' do
    migrate_up

    index = connection.indexes(table).find { |i| i.name == 'index_ledger_accounts_on_slug_currency_when_system' }
    expect(index).to have_attributes(columns: %w[slug currency_code], unique: true)
  end

  it 'backfills owner_role from kind for owned rows only' do
    legacy_insert(owner_type: 'TestCustomer', owner_id: 1, kind: 'asset')
    legacy_insert(owner_type: 'TestCustomer', owner_id: 1, kind: 'liability')
    legacy_insert(owner_type: 'TestCustomer', owner_id: 1, kind: 'asset', currency_code: 'EUR')
    legacy_insert(owner_type: 'TestCustomer', owner_id: 2, kind: 'asset')
    legacy_insert(kind: 'suspense', slug: 'suspense')

    migrate_up

    rows = account_class.order(:id).pluck(:owner_id, :kind, :currency_code, :owner_role)
    expect(rows).to eq([[1, 'asset', 'USD', 'asset'], [1, 'liability', 'USD', 'liability'],
                        [1, 'asset', 'EUR', 'asset'], [2, 'asset', 'USD', 'asset'],
                        [nil, 'suspense', 'USD', nil]])
  end

  it 'leaves backfilled rows valid and the new uniqueness enforced' do
    legacy_insert(owner_type: 'TestCustomer', owner_id: 1, kind: 'asset')
    migrate_up

    legacy = account_class.find_by!(owner_id: 1)
    expect(legacy).to be_valid
    dup = account_class.new(owner_type: 'TestCustomer', owner_id: 1, owner_role: 'asset', kind: :asset,
                            currency_code: 'USD')
    expect(dup).not_to be_valid
    expect(account_class.new(owner_type: 'TestCustomer', owner_id: 1, owner_role: 'gift_card', kind: :asset,
                             currency_code: 'USD')).to be_valid
  end

  it 'rolls back cleanly when no owner holds two accounts of one kind and currency' do
    legacy_insert(owner_type: 'TestCustomer', owner_id: 1, kind: 'asset')
    migrate_up

    ActiveRecord::Migration.suppress_messages { migration.migrate(:down) }

    expect(connection.column_exists?(table, :owner_role)).to be(false)
    expect(connection.index_exists?(table, nil, name: described_class::OLD_INDEX)).to be(true)
  end
end
