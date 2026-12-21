# frozen_string_literal: true

# PACKLINK catalog: data/*.csv -> validated hash -> dist/data/catalog.json (+ db/packlink.sqlite3).
# Ruby stdlib only (CSV, JSON). SQLite is built through the `sqlite3` CLI if it is installed.
#
#   ruby db/catalog.rb          # validate, write db/packlink.sqlite3, print stats
#   require_relative 'db/catalog'; Packlink::Catalog.load  # used by build.rb

require 'csv'
require 'json'
require 'open3'

module Packlink
  module Catalog
    ROOT   = File.expand_path('..', __dir__)
    DATA   = File.join(ROOT, 'data')
    SCHEMA = File.join(__dir__, 'schema.sql')
    DB     = File.join(__dir__, 'packlink.sqlite3')

    TABLES = %w[materials filter_groups filter_options suppliers offers offer_options].freeze
    INTEGER_COLUMNS = %w[
      sort_order min_order_qty length_min_mm length_max_mm width_min_mm width_max_mm
      height_min_mm height_max_mm score_strength score_print score_cost
    ].freeze
    FLOAT_COLUMNS = %w[price_from].freeze

    class Error < StandardError; end

    module_function

    # Raw rows per table, with empty strings turned into nil and numbers cast.
    def read_tables
      TABLES.to_h do |table|
        path = File.join(DATA, "#{table}.csv")
        rows = CSV.read(path, headers: true, encoding: 'UTF-8').map do |row|
          row.to_h.transform_values { |v| v.nil? || v.strip.empty? ? nil : v.strip }.to_h do |k, v|
            v = Integer(v, 10) if v && INTEGER_COLUMNS.include?(k)
            v = Float(v) if v && FLOAT_COLUMNS.include?(k)
            [k, v]
          end
        end
        [table, rows]
      end
    end

    def validate!(t)
      errors = []
      ids = ->(table) { t[table].map { |r| r['id'] } }
      check_unique = lambda do |table|
        dup = ids.(table).group_by(&:itself).select { |_, v| v.size > 1 }.keys
        errors << "#{table}: duplicate id #{dup.join(', ')}" if dup.any?
      end
      %w[materials filter_groups filter_options suppliers].each(&check_unique)

      groups = ids.('filter_groups')
      options = ids.('filter_options')
      suppliers = ids.('suppliers')
      materials = ids.('materials')

      t['filter_options'].each do |o|
        errors << "filter_options #{o['id']}: unknown group #{o['group_id']}" unless groups.include?(o['group_id'])
      end
      t['suppliers'].each do |s|
        %w[name source_url source_type checked_at].each do |col|
          errors << "suppliers #{s['id']}: #{col} is required" if s[col].nil?
        end
        errors << "suppliers #{s['id']}: website is required (we list only companies with an official site)" if s['website'].nil?
        if s['logo']
          errors << "suppliers #{s['id']}: logo file public/images/suppliers/#{s['logo']} not found" unless File.exist?(File.join(__dir__, '..', 'public', 'images', 'suppliers', s['logo']))
          errors << "suppliers #{s['id']}: logo needs logo_source (where it is from, on what basis)" if s['logo_source'].nil?
        end
        unless %w[official catalog press registry].include?(s['source_type'])
          errors << "suppliers #{s['id']}: bad source_type #{s['source_type']}"
        end
      end
      offer_keys = t['offers'].map { |of| [of['supplier_id'], of['material_id']] }
      errors << 'offers: duplicate supplier × material' if offer_keys.uniq.size != offer_keys.size
      t['offer_options'].each do |oo|
        key = [oo['supplier_id'], oo['material_id']]
        errors << "offer_options: no card #{key.join('/')} in offers.csv" unless offer_keys.include?(key)
        errors << "offer_options: unknown option #{oo['option_id']}" unless options.include?(oo['option_id'])
      end
      triples = t['offer_options'].map { |oo| [oo['supplier_id'], oo['material_id'], oo['option_id']] }
      errors << 'offer_options: duplicate rows' if triples.uniq.size != triples.size
      t['offers'].each do |of|
        errors << "offers: unknown supplier #{of['supplier_id']}" unless suppliers.include?(of['supplier_id'])
        errors << "offers: unknown material #{of['material_id']}" unless materials.include?(of['material_id'])
        %w[score_strength score_print score_cost].each do |col|
          errors << "offers #{of['supplier_id']}/#{of['material_id']}: #{col} must be 1..5" if of[col] && !(1..5).cover?(of[col])
        end
      end
      t['suppliers'].each do |s|
        errors << "suppliers #{s['id']}: no offers (no material)" if t['offers'].none? { |of| of['supplier_id'] == s['id'] }
      end

      raise Error, "Catalog data errors:\n  " + errors.join("\n  ") if errors.any?

      t
    end

    # Shape for the site (dist/data/catalog.json and templates).
    def load
      t = validate!(read_tables)
      options_by_offer = t['offer_options'].group_by { |oo| [oo['supplier_id'], oo['material_id']] }
      offers_by_supplier = t['offers'].group_by { |of| of['supplier_id'] }

      offers = t['offers'].each_with_index.map do |of, i|
        supplier = t['suppliers'].find { |s| s['id'] == of['supplier_id'] }
        links = options_by_offer[[of['supplier_id'], of['material_id']]] || []
        of.merge(
          'id' => i + 1,
          'supplier_name' => supplier['name'],
          'options' => links.map { |oo| oo['option_id'] },
          'option_notes' => links.select { |oo| oo['note'] }.to_h { |oo| [oo['option_id'], oo['note']] }
        )
      end

      # Supplier-level view = union of its cards (for search, stats, future supplier pages).
      suppliers = t['suppliers'].map do |s|
        cards = offers.select { |of| of['supplier_id'] == s['id'] }
        # Телефон и почта поставщиков в CSV остаются для внутренней работы, на сайт и в catalog.json не попадают.
        s.reject { |k, _| %w[phone email].include?(k) }.merge(
          'options' => cards.flat_map { |of| of['options'] }.uniq,
          'materials' => (offers_by_supplier[s['id']] || []).map { |of| of['material_id'] }.uniq
        )
      end

      {
        'generated_from' => 'data/*.csv',
        'materials' => t['materials'].sort_by { |m| m['sort_order'] },
        'filter_groups' => t['filter_groups'].sort_by { |g| g['sort_order'] }.map do |g|
          g.merge('options' => t['filter_options'].select { |o| o['group_id'] == g['id'] }.sort_by { |o| o['sort_order'] })
        end,
        'suppliers' => suppliers,
        'offers' => offers,
        'stats' => {
          'suppliers' => suppliers.size,
          'offers' => offers.size,
          'offers_with_price' => offers.count { |of| of['price_from'] },
          'suppliers_todo' => suppliers.count { |s| s['notes'].to_s.include?('TODO') }
        }
      }
    end

    def write_json(path)
      data = load
      File.write(path, JSON.pretty_generate(data))
      data
    end

    # --- SQLite -------------------------------------------------------------

    def sql_value(v)
      case v
      when nil then 'NULL'
      when Integer, Float then v.to_s
      else "'#{v.to_s.gsub("'", "''")}'"
      end
    end

    def to_sql
      t = validate!(read_tables)
      inserts = TABLES.flat_map do |table|
        t[table].each_with_index.map do |row, i|
          row = { 'id' => i + 1 }.merge(row) if table == 'offers'
          "INSERT INTO #{table} (#{row.keys.join(', ')}) VALUES (#{row.values.map { |v| sql_value(v) }.join(', ')});"
        end
      end
      [File.read(SCHEMA), 'BEGIN;', *inserts, 'COMMIT;'].join("\n")
    end

    def sqlite_available?
      system('command -v sqlite3 >/dev/null 2>&1')
    end

    def write_sqlite(path = DB)
      return false unless sqlite_available?

      File.delete(path) if File.exist?(path)
      _out, err, status = Open3.capture3('sqlite3', path, stdin_data: to_sql)
      raise Error, "sqlite3 failed: #{err}" unless status.success?

      true
    end
  end
end

if $PROGRAM_NAME == __FILE__
  Encoding.default_external = Encoding::UTF_8
  data = Packlink::Catalog.load
  if Packlink::Catalog.write_sqlite
    puts "SQLite: #{Packlink::Catalog::DB}"
  else
    puts 'sqlite3 CLI not found: skipped the .sqlite3 file (JSON still works)'
  end
  puts JSON.pretty_generate(data['stats'])
end
