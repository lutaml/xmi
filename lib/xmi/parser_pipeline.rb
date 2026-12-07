# frozen_string_literal: true

module Xmi
  # Composable pipeline for XMI parsing.
  #
  # Each step receives a context hash and returns an updated context hash.
  # New concerns (validation, logging, caching) are added by inserting steps
  # without modifying existing code — Open/Closed Principle.
  #
  # @example
  #   context = { xml: xml_content, root_class: Xmi::Sparx::Root }
  #   result = Xmi::ParserPipeline.run(context)
  #   result[:root]  # => parsed Root instance
  #
  module ParserPipeline
    module Steps
      module FixEncoding
        def self.call(ctx)
          xml = ctx[:xml]
          unless xml.valid_encoding?
            ctx[:xml] = xml
              .encode("UTF-16be", invalid: :replace, replace: "?")
              .encode("UTF-8")
          end
          ctx
        end
      end

      # EA misuses the reserved xmlns attribute as a DATA attribute on
      # GML:/CityGML:ApplicationSchema stereotype elements (values
      # unrelated to real namespace declarations). XML parsers treat
      # xmlns as a namespace declaration, so without renaming, the
      # value is silently dropped. Restored from the original
      # replace_ea_xmlns preprocessing (commit 8da3bfb), which was
      # lost in the lutaml-model 0.8 upgrade.
      module RenameEaXmlnsAttribute
        EA_XMLNS_TAG = %r{(<(?:GML|CityGML):ApplicationSchema[^>]*?)xmlns="([^"]*)"}

        def self.call(ctx)
          ctx[:xml] = ctx[:xml].gsub(EA_XMLNS_TAG, '\1altered_xmlns="\2"')
          ctx
        end
      end

      module InitVersioning
        def self.call(ctx)
          Xmi.init_versioning!
          ctx
        end
      end

      module ParseXml
        def self.call(ctx)
          root_class = ctx[:root_class]
          ctx[:root] = if ctx[:register]
                         root_class.from_xml(ctx[:xml], register: ctx[:register])
                       else
                         VersionRegistry.parse_with_detected_version(
                           ctx[:xml], root_class
                         )
                       end
          ctx
        end
      end

      # Retain the source document (post encoding repair and EA xmlns
      # rename) so an extension loaded afterwards can hydrate this
      # root. Opted in by the Sparx door; generic and custom model
      # parses are not retained.
      module RetainSource
        def self.call(ctx)
          if ctx[:retain_source] && ctx[:root].is_a?(::Xmi::Root)
            RetainedRoots.register(ctx[:root], ctx[:xml], ctx[:register])
          end
          ctx
        end
      end

      module BuildIndex
        def self.call(ctx)
          # Only the Root hierarchy carries an index; custom model
          # classes parsed through the pipeline are left alone.
          ctx[:root].build_index if ctx[:root].is_a?(::Xmi::Root)
          ctx
        end
      end
    end

    DEFAULT_STEPS = [
      Steps::FixEncoding,
      Steps::RenameEaXmlnsAttribute,
      Steps::InitVersioning,
      Steps::ParseXml,
      Steps::RetainSource,
      Steps::BuildIndex,
    ].freeze

    # Run the pipeline with default or custom steps.
    #
    # @param ctx [Hash] Initial context with :xml and :root_class
    # @param steps [Array<Module>] Pipeline steps (defaults to DEFAULT_STEPS)
    # @return [Hash] Final context including :root
    def self.run(ctx, steps: DEFAULT_STEPS)
      steps.reduce(ctx) { |context, step| step.call(context) }
    end
  end
end
