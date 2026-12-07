# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build, Test, and Development Commands

```bash
# Install dependencies
bundle install
bin/setup

# Run all tests (rake's default task also runs RuboCop)
bundle exec rake spec
bundle exec rspec

# Run a single test file
bundle exec rspec spec/xmi/sparx/sparx_root_xmi2013_uml2013_spec.rb

# Run a specific test by line number
bundle exec rspec spec/xmi/sparx/sparx_root_xmi2013_uml2016_spec.rb:610

# Re-run failures recorded in .rspec_status
bundle exec rspec --only-failures
bundle exec rspec --next-failure

# Run against the nokogiri fallback adapter (suite default: leptris)
XMI_XML_ADAPTER=nokogiri bundle exec rspec spec/xmi/sparx/sparx_root_citygml_rel_ns_spec.rb

# Run linter with auto-correct
bundle exec rubocop -A

# Run both tests and linting (default rake task)
bundle exec rake

# Interactive console for experimentation
bin/console

# Benchmarks (dev tooling under Xmi::Performance)
bundle exec rake performance:quick    # fast, less accurate
bundle exec rake performance:json     # JSON output
bundle exec rake performance:compare  # current branch vs main
bundle exec rake performance:run      # 5s per benchmark
```

### RuboCop toolchain note

`Gemfile.lock` is **gitignored** — each machine resolves its own versions, and CI installs lock-free (typically a newer RuboCop than a stale local lock resolves). If local rubocop disagrees with CI:

```bash
bundle update rubocop rubocop-ast rubocop-performance rubocop-rspec rubocop-rake
```

`.rubocop.yml` inherits `riboseinc/oss-guides` over HTTPS and sets `TargetRubyVersion: 3.2`. Use the `rubocop:disable-next Cop` directive form (not `disable-next-line`) — it is the form current RuboCop accepts and requires for single-statement disables. Regenerate `.rubocop_todo.yml` with `bundle exec rubocop --auto-gen-config` only when intentionally re-baselining.

### Releases

Releases are dispatched through `.github/workflows/release.yml` (`workflow_dispatch` with a `next_version` input). Do not hand-edit version files or push tags — the maintainer decides the version number.

## Architecture Overview

This gem converts XMI (XML Metadata Interchange) files into Ruby objects, specifically designed for Enterprise Architect generated XMI files.

### Core Dependencies

- **lutaml-model**: all serializable models inherit from `Lutaml::Model::Serializable`; registers and mapping DSL come from it.
- **moxml**: the runtime XML parser/manipulator (`Moxml.parse`, XPath, attribute access). The library never pins a global adapter on require.
- **leptris**: the preferred test adapter and the suite default (`spec/spec_helper.rb`). Override with `XMI_XML_ADAPTER=nokogiri` for the nokogiri fallback. Runtime code must stay adapter-neutral.

Adapter pitfall: moxml's `xpath("Tag")` matches **children only**, while nokogiri's `search("Tag")` treated the expression as a CSS descendant selector. Use `xpath(".//Tag")` for descendants — this exact difference silently produced attribute-less generated extension classes after the moxml port (PR #118, issue #113).

### Main Entry Point / Parse Pipeline

Every public parse door routes through one module, `Xmi::ParserPipeline`
(`lib/xmi/parser_pipeline.rb`):

- `Xmi.parse(xml)` — auto version detection
- `Xmi.parse_with_version(xml, version)`
- `Xmi::Parsing.parse(xml, options)` — IO coercion, `:version`/`:register`/`:model_class` options
- `Xmi::Sparx::Root.parse_xml(xml)` — also builds `Sparx::Index`

Pipeline steps: `FixEncoding` (repairs invalid UTF-8) →
`RenameEaXmlnsAttribute` (see the EA xmlns quirk below) →
`InitVersioning` → `ParseXml` (detects the version register, or uses
`ctx[:register]` when a door resolved one) → `BuildIndex` (Root
hierarchy only — custom `:model_class` models are skipped). Encoding
repair runs no matter which door a consumer picks;
`parser_pipeline_spec.rb` pins this for all doors.

Adding a parse concern = adding a pipeline step, not editing doors.

### OMG Namespace Version Handling

OMG publishes XMI and UML specifications with dated namespace URIs (e.g., `http://www.omg.org/spec/XMI/20110701`, `20131001`, `20161101`). Documents of any version parse via per-version registers: `NamespaceDetector` scans the namespaces (regex over the first 8KB), `VersionRegistry.detect_register` picks the register (`V20110701` / `V20131001` / `V20161101`), and mixed-version documents extend the primary register's fallback chain. Documents are parsed as-is — the pipeline does **not** rewrite namespace URIs.

Model classes stay version-agnostic by referring to alias namespace classes (`Xmi::Namespace::Omg::Xmi`, `Uml`, `UmlDi`, `UmlDc`) whose `uri` is the canonical 20131001 URI and which set `element_form_default :unqualified`. The aliases are **separate** `Lutaml::Xml::Namespace` subclasses, not subclasses of the `*20131001` classes — class-level `uri` / `prefix_default` are not inherited (see the note in `lib/xmi/namespace/omg.rb`).

Use `element_form_default :unqualified` on the namespace class to model unprefixed child elements of prefixed parents. Do not model that case as `namespace :blank`.

### Version Registers

`V20110701` / `V20131001` / `V20161101` are table entries: each calls
`Versioned.define_version(register_id:, namespaces:, fallbacks:)`
and keeps only its real delta (version-specific `Documentation`/`Extension`
classes plus a `register_models` table), then self-registers with
`VersionRegistry.register_version`. Adding an XMI version = a new
`V20xxxxxx` file (`define_version`, `register_models!`, `register_version`)
+ an autoload in `lib/xmi.rb` + an `init_models!` call in
`Xmi.init_versioning!` (oldest first).

`Versioned` (`lib/xmi/versioned.rb`) creates the `Lutaml::Model::Register`,
binds namespaces, and runs registration; `VersionRegistry`
(`lib/xmi/version_registry.rb`) maps version strings → registers and
extends fallback chains for mixed-namespace documents (binding additional
namespace URIs and adding fallbacks, with cycle prevention). `docs/versioning.md`
documents the fallback model.

### Enterprise Architect's Misuse of the `xmlns` Attribute

**This is a critical quirk to understand when working with EA-generated XMI.**

In standard XML, `xmlns` is a reserved attribute for namespace declarations. However, Enterprise Architect incorrectly uses `xmlns` as a **regular data attribute** on certain stereotype elements (e.g., `GML:ApplicationSchema`, `CityGML:ApplicationSchema`), storing arbitrary URI values unrelated to namespace declarations.

This violates XML conventions and creates parsing conflicts—XML libraries treat `xmlns` as reserved. The workaround runs in the parse pipeline (`ParserPipeline::Steps::RenameEaXmlnsAttribute`): before parsing, `xmlns` is renamed to `altered_xmlns` on `GML:ApplicationSchema` and `CityGML:ApplicationSchema` tags only — legitimate namespace declarations are untouched. `Xmi::EaRoot` extension code generation applies the same rename (`EaRoot::XmlParsing#get_tag_name`) when building classes from MDG XML that defines an attribute literally named `xmlns`. Pinned by `parser_pipeline_spec.rb` against the real `xmi-v2-4-2-default-with-gml.xmi` fixture.

```ruby
class ApplicationSchema < Lutaml::Model::Serializable
  attribute :altered_xmlns, :string  # renamed from xmlns
end
```

### EA Writes Attribute Names Verbatim

Some EA attributes are written in non-camelCase spellings that must be
mapped literally — "correcting" them breaks parsing. Examples:
`package_name` and `associationclass` on `<extendedProperties>` (all
lowercase, no case conversion), pinned by
`spec/xmi/sparx/element/extended_properties_spec.rb`.

### Namespace Architecture

Namespace classes are defined in:
- `lib/xmi/namespace/omg.rb` - OMG namespaces (XMI, UML, UmlDi, UmlDc), version-specific and alias classes
- `lib/xmi/namespace/sparx.rb` - Sparx-specific profiles (SysPhS, GML, EaUml, CustomProfile, CityGML, Extension)
- `lib/xmi/namespace/dynamic.rb` - namespaces created at runtime for unknown extension URIs
- `lib/xmi/namespace.rb` - `Xmi::Namespace::SCOPE`: the canonical 10-namespace scope (OMG core first, then Sparx profiles) shared by `Xmi::Root`'s xml block and `Sparx::Mappings::BaseMapping` (pinned by `spec/xmi/namespace_scope_spec.rb`)

Use version-agnostic alias classes in model definitions:
```ruby
::Xmi::Namespace::Omg::Xmi   # uri = .../XMI/20131001
::Xmi::Namespace::Omg::Uml   # uri = .../UML/20131001
```

### Custom Types with XML Namespace

Custom types in `lib/xmi/type.rb` declare their XML namespace using the `xml do ... end` block:

```ruby
class XmiId < Lutaml::Model::Type::String
  xml do
    namespace ::Xmi::Namespace::Omg::Xmi
  end
end
```

`XmiId`, `XmiIdRef`, `XmiType`, `XmiUuid`, `XmiLabel` all live there.

### Model Definition Pattern

Concrete UML classes inherit from `Xmi::Uml::Base`, which carries
the shared boilerplate (`skip_reference_registration`, `type` and
`id` attrs, UML namespace, and their `map_attribute` lines).
Subclasses declare only their unique attributes and the `root`
element name. Verified via spike: lutaml-model inherits `xml do`
block contents (namespace + map_attribute) from the parent class.

UML Diagram Interchange elements (Bounds, Waypoint, Diagram,
OwnedElement) inherit from `Xmi::UmlDi::Base` instead — same
pattern, different namespace.

`OwnedAttribute`, `OwnedEnd`, and `OwnedParameter` inherit from
`Xmi::Uml::ValueSpecs`, which owns their shared value-specification
surface: `uml_type` (`<type>` element) plus `upper_value` /
`lower_value` / `default_value` with their polymorphic mappings.
Inherited element mappings serialize before subclass mappings, so the
EA-parity order (type, lowerValue, upperValue) comes from the base —
subclasses declare only attributes.

```ruby
# lib/xmi/uml/my_element.rb
module Xmi
  module Uml
    class MyElement < Base
      attribute :name, :string

      xml do
        root "myElement"
        map_attribute "name", to: :name
      end
    end
  end
end
```

Shared XMI identity attributes (`id`, `label`, `uuid`, `href`, `idref`,
`type`) live in `Xmi::XmiIdentity`: include `XmiIdentity::Attributes` and
call `Xmi::XmiIdentity.apply_xml_mappings(self)` inside `xml do`. Centralizing
them prevents divergence bugs (issue #74: `idref` declared as `:string`).

Mappings can also be a reusable class instead of an inline block —
`Xmi::Sparx::Root` does `xml Mappings::BaseMapping`, where `BaseMapping` is a
`Lutaml::Xml::Mapping` subclass (`lib/xmi/sparx/mappings/base_mapping.rb`).

For backward compatibility, raw `Lutaml::Model::Serializable`
inheritance still works but is discouraged for new UML classes.
The small reference-holder classes (AnnotatedElement, MemberEnd,
Type, ImportedPackage) intentionally stay direct from Serializable
because they don't carry the type+id pair that Base provides.

### Dynamic Extension Loading

`Xmi::EaRoot.load_extension(xml_path)` dynamically generates Ruby classes from an EA MDG extension XML file (split across `lib/xmi/ea_root/*`):

- `XmlParsing` reads the module name from `<UMLProfile><Documentation name>` and capitalizes it (e.g. `Citygml`), resolves the namespace URI from `URI` (or a Sparx default), and renames a tag named `xmlns` to `altered_xmlns`.
- `CodeGeneration` creates stereotype classes under `Xmi::EaRoot::{ModuleName}::{ClassName}`. Every `<Tag>` becomes a string attribute; every `<Apply type="...">` becomes a `base_<type>` attribute. Query descendants explicitly (`xpath(".//Tag")`, `xpath(".//Apply")`).
- `NamespaceHandling` resolves the extension URI through `NamespaceRegistry`; unknown URIs create a dynamic namespace class under `Xmi::Namespace::Dynamic::{ModuleName}`.
- `ExtensionLifecycle` injects each generated class into `Xmi::Sparx::Root` as a collection attribute and adds its `root_tag` as a `map_element` entry. This mutates the shared Root class — see Known Issues.

`load_extension` raises if the same extension is already loaded. **Load order is free**: roots parsed through `Sparx::Root.parse_xml` retain their source document (`Xmi::RetainedRoots`, weak references — entries vanish when the root is GC'd), and loading an extension re-parses each retained root whose document contains the extension's element names (a cheap text scan first — re-parsing every retained root OOMs large runs under memory-hungry adapters) and copies the injected attributes onto it. `unload_extension(name)` removes the module constant, the loaded-registry entry, and every attribute, accessor method, and element mapping that extension injected into `Sparx::Root`. Removal is surgical — when an injected element name shares a mapping key with a baseline rule (e.g. `CodeList` alongside `gml_code_list`), only the injected rule is removed.

### Indexing

The pipeline's `BuildIndex` step calls `build_index` on any `Xmi::Root` result; `Xmi::Sparx::Root` overrides it to build `Xmi::Sparx::Index`. The index is a frozen single-pass structure with `xmi_id → name`, packaged elements by id and by UML type, the parent map (`upper_level_map`), extension elements/connectors/attributes by `idref`, and owned attributes by type `idref` (`find_owned_attrs_by_type`). Access it with `root.index`.

### Polymorphic Dispatch

Two situations use lutaml-model's polymorphic dispatch on `xmi:type`:

- `PackagedElement.packaged_element` (and `UmlModel.packaged_element`, plus `nested_classifier` — EA nests child classifiers inside a Class) — dispatches to typed subclasses (`UmlClass`, `Association`, `Interface`, `InstanceSpecification`, etc.). Map: `Xmi::Uml::PACKAGED_ELEMENT_POLYMORPHIC_MAP` in `lib/xmi/uml/packaged_element.rb`.
- `Slot.value`, `OwnedAttribute.upper_value`/`lower_value`/`default_value`, `OwnedEnd.upper_value`/`lower_value`/`default_value`, `OwnedParameter.upper_value`/`lower_value`/`default_value` — dispatch to ValueSpecification subclasses (`OpaqueExpression`, `LiteralString`, `LiteralInteger`, etc.). Map: `Xmi::Uml::VALUE_SPECIFICATION_POLYMORPHIC_MAP` in `lib/xmi/uml/value_specification.rb`.

**Fallback contract:** unknown or missing `xmi:type` resolves to the abstract base (`PackagedElement` / `ValueSpecification`) via the class_map's Hash default value — no crash. Locked in by `spec/xmi/uml/polymorphic_map_contract_spec.rb` and `spec/xmi/uml/polymorphic_robustness_spec.rb`. Two paths land at the base: a missing discriminator short-circuits upstream (the declared attribute type is used); an unknown discriminator hits the Hash default.

### Value Maps (`Xmi::VALUE_MAP`)

`Xmi::VALUE_MAP` (`lib/xmi.rb`) is the shared map for collection elements, and it is **asymmetric**:

- parse (`from:`): nil / empty / omitted all map to `:empty` — the parser materialises an empty collection, preserving absence-vs-empty on input.
- serialize (`to:`): nil / empty / omitted all map to `:omitted` — the element is not emitted.

The `to:` side matches real Sparx output (never emit truly-empty elements) and removed the old post-processing sanitizer step. This is a breaking change from the earlier symmetric map, which emitted `<child/>` for empty collections. `Xmi::Sparx::VALUE_MAP` is an alias of the same constant.

```ruby
map_element "Element", to: :elements, value_map: Xmi::VALUE_MAP
```

### Key Files

| File | Purpose |
|------|---------|
| `lib/xmi.rb` | Main entry point, autoloads, `Xmi::VALUE_MAP`, `Xmi.parse*`, `init_versioning!` |
| `lib/xmi/parser_pipeline.rb` | The parse pipeline — the one module behind every public parse door |
| `lib/xmi/parsing.rb` | `Xmi::Parsing` API (IO coercion, `detect_version`, version queries) |
| `lib/xmi/namespace_detector.rb` | Fast regex namespace/version scan (first 8KB) |
| `lib/xmi/versioned.rb` | Version-register DSL: `define_version` + `register_models` |
| `lib/xmi/version_registry.rb` | Version string → register, mixed-namespace fallback chains |
| `lib/xmi/xmi_identity.rb` | Shared id/label/uuid/href/idref/type attributes + mappings |
| `lib/xmi/root.rb` | Base `Root` class: Documentation, ISO 19103 custom-profile collections, `Model` |
| `lib/xmi/sparx/root.rb` | Sparx `Root`: extra collection attributes, `Mappings::BaseMapping`, index |
| `lib/xmi/sparx/index.rb` | `Sparx::Index`: id/name, packaged elements, parent map, idref lookups |
| `lib/xmi/sparx/mappings/base_mapping.rb` | Reusable `Lutaml::Xml::Mapping` for Sparx Root |
| `lib/xmi/uml/base.rb` | `Xmi::Uml::Base` — common boilerplate for UML classes |
| `lib/xmi/uml_di/base.rb` | `Xmi::UmlDi::Base` — common boilerplate for UMLDI classes |
| `lib/xmi/uml/packaged_element.rb` | `PackagedElement` + `PACKAGED_ELEMENT_POLYMORPHIC_MAP` |
| `lib/xmi/uml/value_specification.rb` | `ValueSpecification` abstract base + `VALUE_SPECIFICATION_POLYMORPHIC_MAP` |
| `lib/xmi/uml/value_specs.rb` | Shared value surface for OwnedAttribute/OwnedEnd/OwnedParameter |
| `lib/xmi/ea_root.rb` | Extension entry points: `load_extension`, `unload_extension`, loaded-registry |
| `lib/xmi/ea_root/code_generation.rb` | Builds stereotype classes from MDG XML |
| `lib/xmi/ea_root/extension_lifecycle.rb` | Injects generated classes/mappings into `Sparx::Root` |
| `lib/xmi/ea_root/xml_parsing.rb` | MDG XML readers; `xmlns` → `altered_xmlns` |
| `lib/xmi/ea_root/namespace_handling.rb` | Extension URI → predefined or dynamic namespace class |
| `lib/xmi/type.rb` | Custom XMI string types with XML namespace declarations |
| `lib/xmi/namespace/omg.rb` | OMG namespace classes (version-specific + aliases) |
| `lib/xmi/namespace/sparx.rb` | Sparx profile namespaces |
| `lib/xmi/namespace_registry.rb` | URI-to-class mapping for namespace lookup |
| `lib/xmi/custom_profile.rb` | ISO 19103 custom-profile models attached to `Xmi::Root` |
| `lib/xmi/{add,delete,replace,difference}.rb` | XMI 2.5 document-change container models |
| `references/` | OMG `XMI.xsd` + EA-exported ISO/CityGML models (ground truth); `references/codes/` is experimental UML 1.3 codegen (Shale-based, not loaded by the gem; open PR #2) |

## Known Issues

- **Extension loading is process-global:** it mutates the shared `Xmi::Sparx::Root` class (attributes, accessor methods, mappings). Load order is free — retained roots hydrate on `load_extension` — and `unload_extension` reverses the injection. Concurrent load/unload and colliding generated class names are not coordinated.

- **Eclipse Papyrus UML models are not supported (issue #3).**

- **Namespace-disjoint attribute deserialization** is not supported under element-level namespaces in lutaml-model: same-local-name attributes in different namespaces collapse into one model slot, document-order dependent (last spelling wins). This affects modelling `xmi:type` (the XMI discriminator) and unprefixed `type` (Sparx's classifier reference) as separate attributes on one element — see the class docstring on `OwnedParameter`. Tracked in lutaml-model#758 with a repro; `spec/xmi/uml/owned_parameter_spec.rb` pins the current behavior in both input orders.

- **The `lutaml-model` gemspec constraint is pinned by `spec/xmi_gemspec_spec.rb`** — changing the dependency range is a deliberate act that updates that spec.

- **Docs drift:** `README.adoc`'s "Namespace Normalization" section and `docs/migration.md` / `docs/versioning.md` describe obsolete behavior — rewriting namespace URIs to 20131001, and a `Xmi::Sparx::Root.parse_xml_with_versioning` method that does not exist. The implemented model is per-version registers with fallback chains (`lib/xmi/version_registry.rb`); trust the code and this file.

## Limitations

This gem is designed for Enterprise Architect generated XMI files and may not work with XMI from other tools.
