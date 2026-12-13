# frozen_string_literal: true

require 'rails_helper'

RSpec.describe WhittakerTech::Midas::Ledger::Account do
  let(:customer) { TestCustomer.create! }

  describe 'validations' do
    it { should validate_presence_of(:currency_code) }

    it 'requires a slug for system (owner-less) accounts' do
      account = described_class.new(kind: :suspense, currency_code: 'USD')
      expect(account).not_to be_valid
      expect(account.errors[:slug]).to be_present
    end

    it 'does not require a slug for owned accounts' do
      account = described_class.new(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      expect(account).to be_valid
    end

    it 'requires a role for owned accounts' do
      account = described_class.new(owner: customer, kind: :asset, currency_code: 'USD')
      expect(account).not_to be_valid
      expect(account.errors[:owner_role]).to include("can't be blank")
    end

    it 'rejects a malformed role' do
      account = described_class.new(owner: customer, owner_role: 'gift card', kind: :asset, currency_code: 'USD')
      expect(account).not_to be_valid
      expect(account.errors[:owner_role]).to include('is invalid')
    end

    it 'normalizes the role (strip and downcase)' do
      account = described_class.create!(owner: customer, owner_role: '  Gift_Card ', kind: :asset, currency_code: 'USD')
      expect(account.owner_role).to eq('gift_card')
    end

    it 'enforces uniqueness per (owner, role, currency) for owned accounts' do
      described_class.create!(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      dup = described_class.new(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      expect(dup).not_to be_valid
      expect(dup.errors[:owner_role]).to include('has already been taken')
    end

    it 'rejects a duplicate role even when the kind differs' do
      described_class.create!(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      dup = described_class.new(owner: customer, owner_role: 'wallet', kind: :liability, currency_code: 'USD')
      expect(dup).not_to be_valid
    end

    it 'allows two accounts of the same kind and currency under one owner with different roles' do
      described_class.create!(owner: customer, owner_role: 'print_credit', kind: :liability, currency_code: 'USD')
      other = described_class.new(owner: customer, owner_role: 'gift_card', kind: :liability, currency_code: 'USD')
      expect(other).to be_valid
      expect { other.save! }.not_to raise_error
    end

    it 'allows the same role for the same owner in a different currency' do
      described_class.create!(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      other = described_class.new(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'EUR')
      expect(other).to be_valid
    end

    it 'allows the same role for different owners' do
      described_class.create!(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      other = described_class.new(owner: TestCustomer.create!, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      expect(other).to be_valid
    end

    it 'enforces the (owner, role, currency) unique index at the database' do
      described_class.create!(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      dup = described_class.new(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      expect { dup.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it 'does not allow a role to change once set' do
      account = described_class.create!(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      account.owner_role = 'gift_card'
      expect(account).not_to be_valid
      expect(account.errors[:owner_role]).to include('cannot be changed once set')
    end

    it 'enforces uniqueness per (slug, currency) for system accounts' do
      described_class.create!(kind: :suspense, slug: 'suspense', currency_code: 'USD')
      dup = described_class.new(kind: :suspense, slug: 'suspense', currency_code: 'USD')
      expect(dup).not_to be_valid
    end

    it 'allows two system accounts of the same kind with different slugs' do
      described_class.create!(kind: :revenue, slug: 'platform-revenue', currency_code: 'USD')
      other = described_class.new(kind: :revenue, slug: 'fees-revenue', currency_code: 'USD')
      expect(other).to be_valid
    end

    it 'does not require a role for system accounts' do
      account = described_class.new(kind: :revenue, slug: 'platform-revenue', currency_code: 'USD')
      expect(account).to be_valid
    end

    it 'rejects a role on a system account' do
      account = described_class.new(kind: :revenue, slug: 'platform-revenue', currency_code: 'USD',
                                    owner_role: 'wallet')
      expect(account).not_to be_valid
      expect(account.errors[:owner_role]).to include('must be blank')
    end

    it 'does not apply role rules to system accounts (still unique by slug and currency)' do
      described_class.create!(kind: :revenue, slug: 'revenue', currency_code: 'USD')
      described_class.create!(kind: :revenue, slug: 'revenue', currency_code: 'EUR')
      expect(described_class.where(slug: 'revenue').count).to eq(2)
    end
  end

  describe '#owned?' do
    it 'is true with an owner and false for a system account' do
      expect(described_class.new(owner: customer)).to be_owned
      expect(described_class.new(slug: 'suspense')).not_to be_owned
    end
  end

  describe '.suspense_for' do
    it 'creates the suspense account for a currency' do
      account = described_class.suspense_for('usd')
      expect(account).to be_suspense
      expect(account.currency_code).to eq('USD')
      expect(account.owner).to be_nil
    end

    it 'is idempotent — repeated calls return the same account' do
      first = described_class.suspense_for('USD')
      second = described_class.suspense_for('USD')
      expect(second.id).to eq(first.id)
    end

    it 'keeps suspense accounts separate per currency' do
      usd = described_class.suspense_for('USD')
      eur = described_class.suspense_for('EUR')
      expect(usd.id).not_to eq(eur.id)
    end
  end

  describe '#balance' do
    it 'is zero with no postings' do
      account = described_class.create!(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      expect(account.balance).to eq(0)
    end

    it 'reflects debits minus credits' do
      asset = described_class.create!(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      revenue = described_class.create!(kind: :revenue, slug: 'revenue', currency_code: 'USD')

      WhittakerTech::Midas::Ledger::Entry.record!(
        currency_code: 'USD',
        occurred_at: Time.current,
        lines: [
          { account: asset, direction: :debit, amount: 1000 },
          { account: revenue, direction: :credit, amount: 1000 }
        ]
      )

      expect(asset.balance).to eq(1000)
      expect(revenue.balance).to eq(-1000)
    end

    it 'ignores postings on an entry that was never finalized' do
      asset = described_class.create!(owner: customer, owner_role: 'wallet', kind: :asset, currency_code: 'USD')
      entry = WhittakerTech::Midas::Ledger::Entry.create!(currency_code: 'USD', occurred_at: Time.current)
      entry.postings.create!(account: asset, direction: :debit, occurred_at: Time.current)

      expect(asset.balance).to eq(0)
    end
  end
end
