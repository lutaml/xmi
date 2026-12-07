# frozen_string_literal: true

require "weakref"

module Xmi
  # Retains the source document of parsed Sparx roots so an extension
  # loaded afterwards can hydrate them (on-demand extension loading).
  #
  # Roots are held weakly: an entry disappears once its root is
  # garbage-collected, and dead entries are pruned on every access.
  module RetainedRoots
    Entry = Struct.new(:ref, :xml, :register)

    class << self
      def register(root, xml, register = nil)
        prune
        # Object ids, not identity keys: an identity-keyed Hash holds
        # strong references, which would defeat the weak retention.
        # rubocop:disable-next Lint/HashCompareByIdentity
        entries[root.object_id] = Entry.new(WeakRef.new(root), xml, register)
      end

      # Re-parse each live root whose document contains any of the
      # extension's element names and copy the named attributes onto it.
      # The cheap name scan keeps load_extension off documents that
      # cannot gain anything from hydration — re-parsing every retained
      # root OOMs large runs under memory-hungry adapters.
      def hydrate(attribute_names, element_names)
        return if attribute_names.empty? || element_names.empty?

        pattern = element_pattern(element_names)
        each_live_entry do |root, xml, register|
          next unless root.is_a?(::Xmi::Sparx::Root)
          next unless xml.match?(pattern)

          fresh = parse(xml, root.class, register)
          attribute_names.each do |name|
            root.public_send(:"#{name}=", fresh.public_send(name))
          end
        end
      end

      def clear
        @entries = {}
      end

      private

      def entries
        @entries ||= {}
      end

      def prune
        entries.delete_if { |_id, entry| !entry.ref.weakref_alive? }
      end

      def each_live_entry
        prune
        entries.each_value do |entry|
          next unless entry.ref.weakref_alive?

          yield entry.ref.__getobj__, entry.xml, entry.register
        end
      end

      def parse(xml, root_class, register)
        Xmi.init_versioning!
        return root_class.from_xml(xml, register: register) if register

        VersionRegistry.parse_with_detected_version(xml, root_class)
      end

      # Local names with an optional namespace prefix: documents write
      # extension elements as <CityGML:CodeList> while the mapping is
      # declared by local name.
      def element_pattern(names)
        alternation = names.uniq.map { |name| Regexp.escape(name) }.join("|")
        Regexp.new("<(?:[\\w.-]+:)?(?:#{alternation})(?=[\\s/>])")
      end
    end
  end
end
