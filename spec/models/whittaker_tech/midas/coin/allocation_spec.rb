# frozen_string_literal: true

require 'rails_helper'

RSpec.describe WhittakerTech::Midas::Coin::Allocation do
  let(:coin) { WhittakerTech::Midas::Coin.value(3_359, 'USD') } # $33.59

  describe 'construction' do
    it 'requires a Coin' do
      expect do
        described_class.new(coin: 'nope', divisor: 10, rounding_policy: :round)
      end.to raise_error(TypeError)
    end

    it 'requires a positive divisor' do
      expect do
        described_class.new(coin:, divisor: 0, rounding_policy: :round)
      end.to raise_error(TypeError)
    end

    it 'rejects a Float zero divisor (0.0 and -0.0)' do
      [0.0, -0.0].each do |zero|
        expect do
          described_class.new(coin:, divisor: zero, rounding_policy: :round)
        end.to raise_error(TypeError)
      end
    end

    it 'rejects NaN and negative Infinity divisors' do
      [Float::NAN, -Float::INFINITY].each do |bad|
        expect do
          described_class.new(coin:, divisor: bad, rounding_policy: :round)
        end.to raise_error(TypeError)
      end
    end

    it 'rejects a negative divisor' do
      expect do
        described_class.new(coin:, divisor: -1, rounding_policy: :round)
      end.to raise_error(TypeError)
    end

    it 'requires a known rounding policy' do
      expect do
        described_class.new(coin:, divisor: 10, rounding_policy: :unknown)
      end.to raise_error(ArgumentError)
    end
  end

  describe '#value' do
    it 'returns a Coin' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)

      expect(allocator.value).to be_a(WhittakerTech::Midas::Coin)
    end

    it 'applies rounding policy correctly' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)

      expect(allocator.value.currency_minor).to eq(336) # 335.9 → 336
    end

    it 'never mutates the original coin' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :floor)

      allocator.value
      expect(coin.currency_minor).to eq(3_359)
    end
  end

  describe 'delegated methods' do
    let(:allocator) { described_class.new(coin:, divisor: 10, rounding_policy: :round) }

    it 'delegates currency_code from coin' do
      expect(allocator.currency_code).to eq('USD')
    end

    it 'delegates decimals from coin' do
      expect(allocator.decimals).to eq(2)
    end

    it 'delegates scale from coin' do
      expect(allocator.scale).to eq(100)
    end
  end

  describe '#price' do
    it 'returns a Coin' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)

      expect(allocator.price(qty: 5)).to be_a(WhittakerTech::Midas::Coin)
    end

    it 'scales linearly from per-subunit value' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)

      expect(allocator.price(qty: 10).currency_minor).to eq(3_359)
    end

    it 'rejects negative quantities' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)

      expect do
        allocator.price(qty: -1)
      end.to raise_error(ArgumentError)
    end

    it 'price(qty: 1) equals value for an evenly divisible coin' do
      even_coin = WhittakerTech::Midas::Coin.value(1000, 'USD')
      allocator = described_class.new(coin: even_coin, divisor: 4, rounding_policy: :round)
      expect(allocator.price(qty: 1)).to eq(allocator.value)
    end

    it 'does not compound rounding across quantity' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)

      per_unit = allocator.value.currency_minor # 336
      total    = allocator.price(qty: 10).currency_minor

      expect(per_unit * 10).to eq(3_360)
      expect(total).to eq(3_359)
    end

    describe 'rounding policy on inexact division' do
      let(:bulk) { WhittakerTech::Midas::Coin.value(10_000, 'USD') }

      it 'honors :ceil (the documented 10_000 per 6 example)' do
        allocator = described_class.new(coin: bulk, divisor: 6, rounding_policy: :ceil)

        expect(allocator.price(qty: 2).currency_minor).to eq(3_334)
      end

      it 'honors :round, :floor and :bankers' do
        results = %i[round floor bankers].index_with do |policy|
          described_class.new(coin: bulk, divisor: 6, rounding_policy: policy).price(qty: 2).currency_minor
        end

        expect(results).to eq(round: 3_333, floor: 3_333, bankers: 3_333)
      end

      WhittakerTech::Midas::ROUNDING_POLICIES.each_key do |policy|
        it "price(qty: 1) equals value for a non-evenly-divisible coin under #{policy}" do
          allocator = described_class.new(coin:, divisor: 10, rounding_policy: policy)

          expect(allocator.price(qty: 1)).to eq(allocator.value)
        end
      end

      it 'rounds the :round case 335.9 up to 336' do
        allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)

        expect(allocator.price(qty: 1).currency_minor).to eq(336)
      end

      it 'breaks :bankers ties to even' do
        five = WhittakerTech::Midas::Coin.value(5, 'USD')
        seven = WhittakerTech::Midas::Coin.value(7, 'USD')
        banker = ->(c) { described_class.new(coin: c, divisor: 2, rounding_policy: :bankers).price(qty: 1) }

        expect([banker.call(five).currency_minor, banker.call(seven).currency_minor]).to eq([2, 4])
      end

      it 'prices quantity 0 at 0' do
        allocator = described_class.new(coin: bulk, divisor: 6, rounding_policy: :ceil)

        expect(allocator.price(qty: 0).currency_minor).to eq(0)
      end

      it 'accepts Float and Rational quantities and Float divisors' do
        allocator = described_class.new(coin: bulk, divisor: 2.5, rounding_policy: :round)

        expect([allocator.price(qty: 1.5).currency_minor, allocator.price(qty: Rational(1, 2)).currency_minor])
          .to eq([6_000, 2_000])
      end

      describe 'with decimal Float inputs' do
        # Float#to_r is the exact binary expansion (0.1 is slightly above 1/10),
        # which would tip these exact decimal results across a rounding boundary.
        def price(minor, policy, divisor: 1, qty: 1)
          coin = WhittakerTech::Midas::Coin.value(minor, 'USD')
          described_class.new(coin:, divisor:, rounding_policy: policy).price(qty:).currency_minor
        end

        WhittakerTech::Midas::ROUNDING_POLICIES.each_key do |policy|
          it "prices 10_000 per 0.1 as exactly 100_000 under #{policy}" do
            expect(price(10_000, policy, divisor: 0.1)).to eq(100_000)
          end

          it "prices 1_000 * 0.07 as exactly 70 under #{policy}" do
            expect(price(1_000, policy, qty: 0.07)).to eq(70)
          end
        end

        it 'accepts a Float divisor and Float quantity together' do
          expect(price(10_000, :ceil, divisor: 0.1, qty: 0.07)).to eq(7_000)
        end
      end

      describe 'with an Infinity divisor' do
        let(:allocator) do
          described_class.new(coin: bulk, divisor: Float::INFINITY, rounding_policy: :round)
        end

        it 'raises FloatDomainError from #price' do
          expect { allocator.price(qty: 1) }.to raise_error(FloatDomainError)
        end

        it 'raises FloatDomainError from #value' do
          expect { allocator.value }.to raise_error(FloatDomainError)
        end
      end

      it 'returns a frozen Coin' do
        allocator = described_class.new(coin: bulk, divisor: 6, rounding_policy: :ceil)

        expect(allocator.price(qty: 2)).to be_frozen
      end
    end
  end

  describe '#inspect' do
    it 'includes the underlying coin' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)
      expect(allocator.inspect).to include(coin.inspect)
    end

    it 'includes the divisor' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)
      expect(allocator.inspect).to include('divisor=10')
    end

    it 'includes the rounding policy' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)
      expect(allocator.inspect).to include('rounding_policy=round')
    end
  end

  describe 'immutability' do
    it 'freezes the underlying coin reference' do
      allocator = described_class.new(coin:, divisor: 10, rounding_policy: :round)
      expect(allocator.coin).to be_frozen
    end
  end
end
