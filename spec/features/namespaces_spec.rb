# frozen_string_literal: true

require_relative '../fixtures/namespaced'

RSpec.describe LowNamespace::Inner::Namespaced do
  subject(:namespaced) { described_class.new }

  describe '#sibling' do
    it 'finds a constant from a module the class is nested in' do
      sibling, name = namespaced.sibling('Cher')

      expect(sibling).to be_a(LowNamespace::Sibling)
      expect(name).to eq('Cher')
    end
  end

  describe '.sibling_class' do
    it 'finds a constant from a module the class is nested in' do
      expect(described_class.sibling_class('Cher')).to eq([LowNamespace::Sibling, 'Cher'])
    end
  end
end
