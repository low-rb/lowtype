# frozen_string_literal: true

require_relative '../expressions/value_expression'
require_relative '../definitions/evaluator'

module Low
  # Redefine methods to have their arguments and return values type checked.
  # ┌────────┐     ┌─────────┐     ┌─────────────┐     ┌─────────┐     ┌─────────┐
  # │ Lowkey │     │ Proxies │     │ Expressions │     │ LowType │     │ Methods │
  # └────┬───┘     └────┬────┘     └──────┬──────┘     └────┬────┘     └────┬────┘
  #      │              │                 │                 │               │
  #      │ Parses AST   │                 │                 │               │
  #      ├─────────────►│                 │                 │               │
  #      │              │                 │                 │               │
  #      │              │ Stores          │                 │               │
  #      │              ├────────────────►│                 │               │
  #      │              │                 │                 │               │
  #      │              │                 │ Evaluates       │               │
  #      │              │                 │◄────────────────┤               │
  #      │              │                 │                 │               │
  #      │              │                 │                 │ Redefines <-- YOU ARE HERE.
  #      │              │                 │                 ├──────────────►│
  #      │              │                 │                 │               │
  #      │              │                 │ Validates       │               │
  #      │              │                 │◄┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈┤
  #      │              │                 │                 │               │
  class Redefiner
    class << self
      def redefine(method_proxies:, class_proxy:, klass: nil)
        return typed_methods(method_proxies:, class_proxy:) if LowType.config.type_checking

        case LowType.config.disable_mode
        when :shim
          shimmed_methods(method_proxies:, class_proxy:)
        when :strip
          strip_types(method_proxies:, class_proxy:, klass:)
        end
      end

      def untyped_shimmed_args(args:, kwargs:, method_proxy:) # rubocop:disable Metrics/AbcSize
        method_proxy.params_with_expressions.each do |param_proxy|
          positional = %i[pos_req pos_opt].include?(param_proxy.type)
          value = positional ? args[param_proxy.position] : kwargs[param_proxy.name]

          next unless value.nil?
          raise param_proxy.error_type, param_proxy.error_message(value:) if param_proxy.expression.required?

          value = param_proxy.expression.default_value # Default value can still be `nil`.
          value = value.value if value.is_a?(ValueExpression)
          positional ? args[param_proxy.position] = value : kwargs[param_proxy.name] = value
        end

        [args, kwargs]
      end

      private

      def typed_methods(method_proxies:, class_proxy:) # rubocop:disable Metrics
        Module.new do
          method_proxies.values.filter(&:expressions?).each do |method_proxy|
            define_method(method_proxy.name) do |*args, **kwargs|
              method_proxy.params_with_expressions.each do |param_proxy|
                positional = %i[pos_req pos_opt].include?(param_proxy.type)

                value = positional ? args[param_proxy.position] : kwargs[param_proxy.name]
                value = param_proxy.expression.default_value if value.nil? && !param_proxy.expression.required?

                param_proxy.expression.validate!(value:, proxy: param_proxy)
                value = value.value if value.is_a?(ValueExpression)

                positional ? args[param_proxy.position] = value : kwargs[param_proxy.name] = value
              end

              if (return_proxy = method_proxy.return_proxy)
                return_value = super(*args, **kwargs)
                return_proxy.expression.validate!(value: return_value, proxy: return_proxy)
                return return_value
              end

              super(*args, **kwargs)
            end

            private method_proxy.name if class_proxy.private_start_line && method_proxy.start_line > class_proxy.private_start_line
          end
        end
      end

      def shimmed_methods(method_proxies:, class_proxy:)
        Module.new do
          method_proxies.values.filter(&:expressions?).each do |method_proxy|
            # You are now in the binding of both LowType and the includer class.
            define_method(method_proxy.name) do |*args, **kwargs|
              # NOTE: Type checking is currently disabled via shim. See 'config.type_checking'.
              args, kwargs = Low::Redefiner.untyped_shimmed_args(args:, kwargs:, method_proxy:)
              super(*args, **kwargs)
            end

            private method_proxy.name if class_proxy.private_start_line && method_proxy.start_line > class_proxy.private_start_line
          end
        end
      end

      def strip_types(method_proxies:, class_proxy:, klass:)
        method_proxies.values.filter(&:expressions?).each do |method_proxy|
          method_proxy.rewrite_signature

          # Class methods are evaluated on the singleton class but "def self.method" would define a method on the
          # singleton class's own singleton class. So methods with a receiver are evaluated in the class instead.
          target = klass.singleton_class? && method_proxy.receiver? ? klass.attached_object : klass
          evaluate_nested(target:, source: method_proxy.export, file_path: method_proxy.file_path, line: method_proxy.start_line)

          if class_proxy.private_start_line && method_proxy.start_line > class_proxy.private_start_line
            klass.send(:private, method_proxy.name)
          end
        end

        nil
      end

      # A method evaluated with "class_eval" finds constants in its class but not in the modules the class is nested in,
      # like "TrieNode" from "Rain::TrieNode", which Ruby finds for the method as written. So the method is evaluated
      # inside each module and class of the target's name. The method still reports its own file and line.
      # A method in "class << self" is evaluated inside "class << self" in its class, so it finds its class's constants
      # too, like "BODY_METHODS" in "Low::RequestParser", rather than only the singleton class's.
      def evaluate_nested(target:, source:, file_path:, line:)
        singleton = target.singleton_class? && target.attached_object.is_a?(Module)
        namespaces = nesting(target: singleton ? target.attached_object : target)
        return target.class_eval(source, file_path, line) unless namespaces

        opening = namespaces.map { |namespace| "#{namespace.is_a?(Class) ? 'class' : 'module'} #{namespace.name.split('::').last};" }
        opening << 'class << self;' if singleton
        closing = ' end;' * opening.size
        TOPLEVEL_BINDING.eval("#{opening.join(' ')} #{source}\n#{closing}", file_path, line)
      end

      # Each module and class in the target's name, like [Rain, Rain::TrieNode], or nil for an anonymous class.
      def nesting(target:)
        name = target.name
        return nil if name.nil? || target.singleton_class?

        parts = name.split('::')
        namespaces = parts.each_index.map { |index| Object.const_get(parts[0..index].join('::')) }
        return nil unless namespaces.last.equal?(target)

        namespaces
      rescue NameError
        nil
      end
    end
  end
end
