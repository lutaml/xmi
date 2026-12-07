# frozen_string_literal: true

module Xmi
  class EaRoot
    module ExtensionLifecycle
      # Inject extension classes, attributes, and element mappings into
      # Xmi::Sparx::Root and record what was added so unload can reverse
      # it. Roots parsed before this call are hydrated from their
      # retained source documents.
      def update_mappings(module_name)
        new_klasses = all_new_klasses(module_name)
        state = { attributes: {}, mappings: [] }
        inject_model_attributes(new_klasses, module_name, state)
        inject_model_xml_mappings(new_klasses, module_name, state)
        injected_state[module_name] = state
        element_names = state[:mappings].map { |_key, rule| rule.name }
        RetainedRoots.hydrate(state[:attributes].keys, element_names)
      end

      # Remove exactly what update_mappings added for this extension.
      #
      # Shared element keys keep their baseline rules: an extension that
      # maps CodeList alongside the predefined gml_code_list mapping only
      # removes its own rule, not the whole key.
      def remove_mappings(module_name)
        state = injected_state.delete(module_name)
        return unless state

        restore_attributes(state[:attributes])
        restore_element_mappings(state[:mappings])
        Xmi::Sparx::Root.clear_cache
      end

      private

      def injected_state
        @injected_state ||= {}
      end

      def inject_model_attributes(new_klasses, module_name, state)
        sparx_root = Xmi::Sparx::Root
        new_klasses.each do |klass_name|
          method_name = Lutaml::Model::Utils.snake_case(klass_name).to_sym
          full_klass = EaRoot.const_get(module_name).const_get(klass_name)

          previous = sparx_root.class_attributes[method_name]
          before_methods = defined_methods(sparx_root)
          sparx_root.attribute method_name, full_klass, collection: true

          state[:attributes][method_name] = {
            previous: previous,
            methods: defined_methods(sparx_root) - before_methods,
          }
        end
      end

      def inject_model_xml_mappings(new_klasses, module_name, state)
        map_entries = collect_map_entries(new_klasses, module_name)
        return if map_entries.empty?

        mapping = Xmi::Sparx::Root.mappings[:xml]
        before = rules_snapshot(mapping)
        apply_map_entries(map_entries)
        state[:mappings] = added_rules(mapping, before)
      end

      def collect_map_entries(new_klasses, module_name)
        new_klasses.filter_map do |klass_name|
          klass = EaRoot.const_get(module_name).const_get(klass_name)
          next unless klass.root_tag

          [klass.root_tag, Lutaml::Model::Utils.snake_case(klass_name).to_sym]
        end
      end

      def apply_map_entries(map_entries)
        Xmi::Sparx::Root.class_eval do
          xml do
            map_entries.each do |element_name, method_sym|
              map_element element_name, to: method_sym,
                                        value_map: Xmi::VALUE_MAP
            end
          end
        end
      end

      def restore_attributes(attributes)
        sparx_root = Xmi::Sparx::Root
        attributes.each do |name, entry|
          if entry[:previous]
            sparx_root.class_attributes[name] = entry[:previous]
          else
            sparx_root.class_attributes.delete(name)
            entry[:methods].each do |method_name|
              remove_defined_method(sparx_root, method_name)
            end
          end
        end
      end

      def restore_element_mappings(rules)
        return if rules.empty?

        mapping = Xmi::Sparx::Root.mappings[:xml]
        rules.group_by(&:first).each do |key, additions|
          restore_element_key(mapping, key, additions.map(&:last))
        end
        mapping.finalize(Xmi::Sparx::Root)
      end

      def restore_element_key(mapping, key, injected)
        current = mapping.elements_hash[key]
        return unless current

        remaining = Array(current).reject do |rule|
          injected.any? { |candidate| candidate.equal?(rule) }
        end
        write_element_rules(mapping, key, remaining)
      end

      def write_element_rules(mapping, key, remaining)
        return mapping.elements_hash.delete(key) if remaining.empty?

        mapping.elements_hash[key] =
          remaining.length == 1 ? remaining.first : remaining
      end

      def defined_methods(klass)
        klass.instance_methods(false) + klass.private_instance_methods(false)
      end

      def remove_defined_method(klass, method_name)
        return unless defined_methods(klass).include?(method_name)

        klass.remove_method(method_name)
      end

      def rules_snapshot(mapping)
        mapping.elements_hash.transform_values { |value| Array(value).dup }
      end

      def added_rules(mapping, before)
        mapping.elements_hash.flat_map do |key, value|
          existing = before[key] || []
          Array(value).reject do |rule|
            existing.any? { |candidate| candidate.equal?(rule) }
          end.map { |rule| [key, rule] }
        end
      end

      def all_new_klasses(module_name)
        EaRoot.const_get(module_name).constants.select do |c|
          EaRoot.const_get(module_name).const_get(c).is_a? Class
        end
      end
    end
  end
end
