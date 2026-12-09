# frozen_string_literal: true

require "spec_helper"

RSpec.describe Xmi::EaRoot do
  describe ".load_extension" do
    context "with CityGML MDG" do
      let(:mdg_path) { fixtures_path("CityGML_MDG_Technology.xml") }

      after do
        described_class.unload_extension("Citygml") if described_class.extension_loaded?("Citygml")
      end

      it "creates module with correct name" do
        described_class.load_extension(mdg_path)
        expect(described_class.const_defined?(:Citygml)).to be true
      end

      it "creates expected classes" do
        described_class.load_extension(mdg_path)
        klasses = described_class::Citygml.constants.select do |c|
          described_class::Citygml.const_get(c).is_a?(Class)
        end
        expect(klasses).not_to be_empty
      end

      it "gives stereotype classes their nested tag and apply-on attributes" do
        described_class.load_extension(mdg_path)

        expect(described_class::Citygml::CodeList.attributes.keys)
          .to include(:as_dictionary, :xsd_encoding_rule, :base_class)
        expect(described_class::Citygml::ApplicationSchema.attributes.keys)
          .to include(:base_package, :target_namespace)
      end

      it "raises if loaded twice" do
        described_class.load_extension(mdg_path)
        expect do
          described_class.load_extension(mdg_path)
        end.to raise_error(ArgumentError)
      end

      it "hydrates a root parsed before loading" do
        xml = cached_fixture("xmi-v2-4-2-default-with-citygml.xmi")
        root = Xmi::Sparx::Root.parse_xml(xml)

        described_class.load_extension(mdg_path)

        expect(root.code_list).to be_instance_of(Array)
        expect(root.code_list.first).to be_instance_of(Xmi::EaRoot::Citygml::CodeList)
        expect(root.code_list.first.base_class)
          .to eq("EAID_63F44B99_981E_41ba_8BF9_0B7231BD321A")
      end

      it "hydrates only documents containing the extension elements" do
        xml = cached_fixture("xmi-v2-4-2-default-with-citygml.xmi")
        matching_root = Xmi::Sparx::Root.parse_xml(xml)
        plain_xml = <<~XML
          <xmi:XMI xmlns:xmi="http://www.omg.org/spec/XMI/20131001"
                   xmlns:uml="http://www.omg.org/spec/UML/20131001">
            <uml:Model xmi:id="m1" name="Plain"/>
          </xmi:XMI>
        XML
        plain_root = Xmi::Sparx::Root.parse_xml(plain_xml)

        described_class.load_extension(mdg_path)

        expect(matching_root.code_list).to be_instance_of(Array)
        # The root was parsed before the extension was loaded, so it
        # cannot hydrate extension elements. The attribute injected
        # afterwards reads back as its collection default ([]), not nil
        # — compare emptiness, not the sentinel.
        expect(Array(plain_root.code_list)).to be_empty
      end

      it "parses extension elements when loaded before parsing" do
        described_class.load_extension(mdg_path)
        xml = cached_fixture("xmi-v2-4-2-default-with-citygml.xmi")
        root = Xmi::Sparx::Root.parse_xml(xml)

        expect(root.code_list).to be_instance_of(Array)
      end
    end

    context "with ISO19103 MDG" do
      let(:mdg_path) { fixtures_path("ISO19103MDG v1.0.0-beta.xml") }

      after do
        described_class.unload_extension("Iso19103") if described_class.extension_loaded?("Iso19103")
      end

      it "creates module with correct name" do
        described_class.load_extension(mdg_path)
        expect(described_class.const_defined?(:Iso19103)).to be true
      end

      it "creates expected classes including abstract class" do
        described_class.load_extension(mdg_path)
        klasses = described_class::Iso19103.constants.select do |c|
          described_class::Iso19103.const_get(c).is_a?(Class)
        end
        expect(klasses).to include(:AbstractSchema, :GIClass, :GICodeSet)
      end

      it "all generated classes respond to root_tag" do
        described_class.load_extension(mdg_path)
        klasses = described_class::Iso19103.constants.select do |c|
          described_class::Iso19103.const_get(c).is_a?(Class)
        end
        klasses.each do |name|
          klass = described_class::Iso19103.const_get(name)
          expect { klass.root_tag }.not_to(
            raise_error,
            "Class #{name} should have root_tag",
          )
        end
      end

      it "abstract classes have root_tag returning nil" do
        described_class.load_extension(mdg_path)
        klass = described_class::Iso19103::GIElement
        expect(klass.root_tag).to be_nil
      end

      it "stereotype classes have root_tag returning element name" do
        described_class.load_extension(mdg_path)
        klass = described_class::Iso19103::GIClass
        expect(klass.root_tag).to eq("GI_Class")
      end

      it "registers extension as loaded" do
        described_class.load_extension(mdg_path)
        expect(described_class.extension_loaded?("Iso19103")).to be true
      end
    end
  end

  describe ".unload_extension" do
    let(:mdg_path) { fixtures_path("CityGML_MDG_Technology.xml") }

    after do
      described_class.unload_extension("Citygml") if described_class.extension_loaded?("Citygml")
    end

    it "removes the module" do
      described_class.load_extension(mdg_path)
      described_class.unload_extension("Citygml")
      expect(described_class.const_defined?(:Citygml)).to be false
    end

    it "clears tracking" do
      described_class.load_extension(mdg_path)
      described_class.unload_extension("Citygml")
      expect(described_class.extension_loaded?("Citygml")).to be false
    end

    it "removes injected attributes and accessor methods" do
      described_class.load_extension(mdg_path)

      expect(Xmi::Sparx::Root.attributes).to have_key(:code_list)
      expect(Xmi::Sparx::Root.instance_methods(false)).to include(:code_list)

      described_class.unload_extension("Citygml")

      expect(Xmi::Sparx::Root.attributes).not_to have_key(:code_list)
      expect(Xmi::Sparx::Root.instance_methods(false)).not_to include(:code_list)
    end

    it "removes injected mappings but keeps baseline rules on the same element" do
      described_class.load_extension(mdg_path)
      targets_after_load = Xmi::Sparx::Root.mappings[:xml].elements.map(&:to)
      expect(targets_after_load).to include(:code_list, :gml_code_list)

      described_class.unload_extension("Citygml")

      targets_after_unload = Xmi::Sparx::Root.mappings[:xml].elements.map(&:to)
      expect(targets_after_unload).not_to include(:code_list)
      expect(targets_after_unload).to include(:gml_code_list)
    end
  end

  describe ".extension_loaded?" do
    it "returns false for unknown extension" do
      expect(described_class.extension_loaded?("NonExistent")).to be false
    end
  end
end
