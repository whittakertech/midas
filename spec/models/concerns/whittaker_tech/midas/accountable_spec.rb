# frozen_string_literal: true

require 'rails_helper'

RSpec.describe WhittakerTech::Midas::Accountable do
  let(:customer) { TestCustomer.create! }
  let(:account_class) { WhittakerTech::Midas::Ledger::Account }

  describe '.has_account' do
    it 'defines a find-or-create accessor and a role-scoped association' do
      expect(customer).to respond_to(:gift_card_account, :gift_card_accounts)
    end

    it 'creates the account with the declared kind and role, owned by the host' do
      account = customer.gift_card_account('USD')

      expect(account).to be_persisted
      expect(account).to have_attributes(owner: customer, owner_role: 'gift_card', kind: 'liability',
                                         currency_code: 'USD')
    end

    it 'is idempotent' do
      first = customer.gift_card_account('USD')

      expect(customer.gift_card_account('USD').id).to eq(first.id)
    end

    it 'normalizes the currency code' do
      expect(customer.gift_card_account(' usd ').id).to eq(customer.gift_card_account('USD').id)
    end

    it 'keeps currencies separate within a role' do
      expect(customer.gift_card_account('USD').id).not_to eq(customer.gift_card_account('EUR').id)
    end

    it 'gives one owner distinct accounts per role, same kind and currency' do
      credit = customer.print_credit_account('USD')
      gift = customer.gift_card_account('USD')

      expect(credit.id).not_to eq(gift.id)
      expect([credit.kind, gift.kind].uniq).to eq(['liability'])
      expect(customer.midas_ledger_accounts).to contain_exactly(credit, gift)
    end

    it 'scopes the role association to its own role' do
      credit = customer.print_credit_account('USD')
      gift_usd = customer.gift_card_account('USD')
      gift_eur = customer.gift_card_account('EUR')

      expect(customer.gift_card_accounts).to contain_exactly(gift_usd, gift_eur)
      expect(customer.print_credit_accounts).to contain_exactly(credit)
    end

    it 'does not share accounts between owners' do
      other = TestCustomer.create!

      expect(other.gift_card_account('USD').id).not_to eq(customer.gift_card_account('USD').id)
    end

    it 'raises for an unsaved owner' do
      expect { TestCustomer.new.gift_card_account('USD') }.to raise_error(ActiveRecord::RecordNotSaved)
    end

    it 'restricts destroying an owner that holds accounts' do
      customer.gift_card_account('USD')

      expect(customer.destroy).to be(false)
      expect(customer.errors).not_to be_empty
    end

    it 'rejects an unknown kind at declaration' do
      host = Class.new(ApplicationRecord) { include WhittakerTech::Midas::Accountable }

      expect { host.has_account :x, kind: :bogus }.to raise_error(ArgumentError, /unknown account kind/)
    end

    it 'rejects an invalid role name at declaration' do
      host = Class.new(ApplicationRecord) { include WhittakerTech::Midas::Accountable }

      expect { host.has_account 'Gift Card', kind: :asset }.to raise_error(ArgumentError, /invalid account name/)
    end
  end

  describe 'concurrent creation' do
    let(:relation) { customer.midas_ledger_accounts.for_role('gift_card') }

    before { allow(customer.midas_ledger_accounts).to receive(:for_role).and_return(relation) }

    it 'retries once when the unique index rejects a racing insert' do
      winner = customer.gift_card_account('USD')
      calls = 0
      allow(relation).to receive(:find_or_create_by!).and_wrap_original do |original, *args, &block|
        calls += 1
        raise ActiveRecord::RecordNotUnique, 'race' if calls == 1

        original.call(*args, &block)
      end

      expect(customer.gift_card_account('USD').id).to eq(winner.id)
    end

    it 'gives up after the bounded retry' do
      allow(relation).to receive(:find_or_create_by!).and_raise(ActiveRecord::RecordNotUnique, 'race')

      expect { customer.gift_card_account('USD') }.to raise_error(ActiveRecord::RecordNotUnique)
      expect(relation).to have_received(:find_or_create_by!).twice
    end
  end
end
