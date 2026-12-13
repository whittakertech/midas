# frozen_string_literal: true

# Accountable lets a host model own role-distinguished ledger accounts, the
# way {WhittakerTech::Midas::Bankable} lets it own coins. One owner can hold
# several accounts of the same kind and currency, told apart by role.
#
# @example
#   class Customer < ApplicationRecord
#     include WhittakerTech::Midas::Accountable
#
#     has_account :print_credit, kind: :liability
#     has_account :gift_card,    kind: :liability
#   end
#
#   customer.gift_card_account('USD')   # find-or-create the USD gift_card account
#   customer.gift_card_accounts         # every currency's gift_card account
#   customer.gift_card_account('USD').balance
#   customer.midas_ledger_accounts      # all of the owner's accounts, any role
#
# == Associations Created
#
# When included, `midas_ledger_accounts` (polymorphic has_many, as `owner`) is
# added with `dependent: :restrict_with_error`: ledger accounts back immutable
# postings, so destroying an owner never silently deletes them.
#
# == Methods Created by has_account
#
# For `has_account :gift_card, kind: :liability`:
#
# - `gift_card_accounts`: has_many scoped to the `gift_card` role (one per currency)
# - `gift_card_account(currency_code)`: finds or creates the account for that
#   currency, with the declared kind and the role `gift_card`
#
# The role is the declared name: it is stored on the account's `owner_role` and
# is immutable, so renaming a declaration later orphans existing accounts.
#
# @since 0.6.0
module WhittakerTech::Midas::Accountable
  extend ActiveSupport::Concern

  ROLE_FORMAT = /\A[a-z0-9_]+\z/
  ROLE_MAX_LENGTH = 64

  included do
    has_many :midas_ledger_accounts,
             as: :owner,
             class_name: 'WhittakerTech::Midas::Ledger::Account',
             dependent: :restrict_with_error
  end

  class_methods do
    # Declares a role-scoped ledger account on the host.
    #
    # @param name [Symbol, String] the role (lowercase letters, digits, underscores; at most 64)
    # @param kind [Symbol, String] the account kind used when the account is created
    #   (one of {WhittakerTech::Midas::Ledger::Account::KINDS})
    # @raise [ArgumentError] if the name is not a valid role or the kind is unknown
    #
    # @example
    #   has_account :print_credit, kind: :liability
    def has_account(name, kind:)
      role = name.to_s
      kind = midas_account_kind!(kind)
      midas_account_role!(role)

      # rubocop:disable Rails/HasManyOrHasOneDependent -- `dependent:` lives on the
      # base midas_ledger_accounts association; every role scope shares those rows.
      has_many :"#{role}_accounts",
               -> { for_role(role) },
               as: :owner,
               class_name: 'WhittakerTech::Midas::Ledger::Account'
      # rubocop:enable Rails/HasManyOrHasOneDependent

      define_method(:"#{role}_account") do |currency_code|
        midas_find_or_create_account(role, kind, currency_code)
      end
    end

    private

    def midas_account_role!(role)
      return if role.match?(ROLE_FORMAT) && role.length <= ROLE_MAX_LENGTH

      raise ArgumentError, "invalid account name #{role.inspect}: lowercase letters, digits and underscores, " \
                           "at most #{ROLE_MAX_LENGTH}"
    end

    def midas_account_kind!(kind)
      kinds = WhittakerTech::Midas::Ledger::Account::KINDS
      return kinds.fetch(kind.to_sym) if kinds.key?(kind.to_s.to_sym)

      raise ArgumentError, "unknown account kind #{kind.inspect}: expected one of #{kinds.keys.inspect}"
    end
  end

  private

  # Finds or creates this owner's account for a role and currency.
  #
  # Wrapped in the same bounded retry as `Account.suspense_for`: two callers
  # racing to create the first account both miss the lookup, the unique index
  # on `(owner_type, owner_id, owner_role, currency_code)` makes the loser's
  # insert raise RecordNotUnique, and the retry finds the winner's row.
  #
  # @return [WhittakerTech::Midas::Ledger::Account]
  def midas_find_or_create_account(role, kind, currency_code)
    iso = currency_code.to_s.strip.upcase
    attempts = 0
    begin
      midas_ledger_accounts.for_role(role).find_or_create_by!(currency_code: iso) { |account| account.kind = kind }
    rescue ActiveRecord::RecordNotUnique
      attempts += 1
      retry if attempts <= 1
      raise
    end
  end
end
