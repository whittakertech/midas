# frozen_string_literal: true

# A generic polymorphic-owner target for Ledger::Account specs. Declares two
# role-scoped accounts of the same kind to exercise Accountable.
class TestCustomer < ApplicationRecord
  include WhittakerTech::Midas::Accountable

  has_account :print_credit, kind: :liability
  has_account :gift_card, kind: :liability
end
