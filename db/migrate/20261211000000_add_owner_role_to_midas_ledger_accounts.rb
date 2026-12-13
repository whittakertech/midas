# frozen_string_literal: true

require 'whittaker_tech/midas'

# Owned ledger accounts become unique per (owner, role, currency) instead of
# per (owner, kind, currency), so one owner can hold several accounts of the
# same kind and currency, told apart by role (print_credit, gift_card, ...).
#
# Existing owned rows were unique under the old (owner, kind, currency) index,
# so copying kind into owner_role keeps them unique under the new one. System
# accounts (no owner) get no role and keep the partial (slug, currency_code)
# index.
class AddOwnerRoleToMidasLedgerAccounts < ActiveRecord::Migration[6.1]
  OLD_INDEX = 'index_ledger_accounts_on_owner_kind_currency'
  NEW_INDEX = 'index_ledger_accounts_on_owner_role_currency'

  def up
    table = WhittakerTech::Midas.table_name('ledger_accounts')

    add_column table, :owner_role, :string, limit: 64
    execute "UPDATE #{quote_table_name(table)} SET owner_role = kind WHERE owner_id IS NOT NULL"

    remove_index table, name: OLD_INDEX
    add_index table, %i[owner_type owner_id owner_role currency_code], unique: true, name: NEW_INDEX
  end

  # Fails with a unique-index violation if any owner now holds two accounts of
  # the same kind and currency under different roles: those cannot be
  # represented in the old schema, and silently dropping one would lose ledger
  # history. Merge or remove them first.
  def down
    table = WhittakerTech::Midas.table_name('ledger_accounts')

    remove_index table, name: NEW_INDEX
    add_index table, %i[owner_type owner_id kind currency_code], unique: true, name: OLD_INDEX
    remove_column table, :owner_role
  end
end
