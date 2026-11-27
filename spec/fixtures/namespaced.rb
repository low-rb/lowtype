# frozen_string_literal: true

require_relative '../../lib/lowtype'

module LowNamespace
  class Sibling; end

  module Inner
    class Namespaced
      include LowType

      # Finds Sibling through the modules it's nested in, as Ruby does for the method as written.
      def sibling(name = String)
        [Sibling.new, name]
      end

      def self.sibling_class(name = String)
        [Sibling, name]
      end

      GREETING = 'Hi'

      class << self
        # Finds its own class's constant and a sibling, as Ruby does inside "class << self".
        def greeting(name = String)
          [GREETING, Sibling, name]
        end
      end
    end
  end
end
