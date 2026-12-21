#!/usr/bin/env ruby
# frozen_string_literal: true

# Static build for PACKLINK: content/content.yml + src/templates/*.erb -> dist/
# Ruby stdlib only (ERB, YAML, JSON, FileUtils). Run: ruby build.rb

Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = Encoding::UTF_8

require 'erb'
require 'yaml'
require 'json'
require 'fileutils'
require 'digest'
require_relative 'db/catalog'

module Packlink
  ROOT    = File.expand_path(__dir__)
  SRC     = File.join(ROOT, 'src')
  DIST    = File.join(ROOT, 'dist')
  PUBLIC  = File.join(ROOT, 'public')
  CONTENT = File.join(ROOT, 'content', 'content.yml')
  MEDIA   = File.join(ROOT, 'content', 'media.yml')
  ARTICLES = File.join(ROOT, 'content', 'articles.yml')

  # Order matters: tokens first, then base, then one file per component.
  STYLES = %w[
    tokens base header hero entry-cards supplier-logos how-it-works
    news-strip popular-solution testimonials partner-cta footer subpage materials media calculator suppliers login article
  ].freeze

  PAGES = [
    { template: 'index',      path: '/',           out: 'index.html' },
    { template: 'media',      path: '/media/',      out: 'media/index.html' },
    { template: 'suppliers',  path: '/suppliers/',  out: 'suppliers/index.html' },
    { template: 'materials',  path: '/materials/',  out: 'materials/index.html' },
    { template: 'calculator', path: '/calculator/', out: 'calculator/index.html' },
    { template: 'privacy',    path: '/privacy/',    out: 'privacy/index.html' },
    # Заглушка «скоро откроемся»: без шапки и подвала, не индексируется (Figma 1545:1197)
    { template: 'login',      path: '/login/',      out: 'login/index.html', bare: true, noindex: true }
  ].freeze

  # Rendering context for templates. `c` is the content hash.
  class View
    include ERB::Util

    attr_reader :c, :page, :assets

    def initialize(content, page, assets)
      @c = content
      @page = page
      @assets = assets
    end

    def render_file(path, locals = {})
      b = binding
      locals.each { |k, v| b.local_variable_set(k, v) }
      ERB.new(File.read(path), trim_mode: '-').result(b)
    end

    def partial(name, locals = {})
      render_file(File.join(SRC, 'templates', 'partials', "_#{name}.html.erb"), locals)
    end

    def index?
      page[:path] == '/'
    end

    # Anchors like "#media" must point back to the home page from sub-pages.
    def nav_href(href)
      return href unless href.start_with?('#')

      index? ? href : "/#{href}"
    end

    def abs_url(path)
      c['site']['url'].to_s.chomp('/') + path
    end

    def page_title
      return c['seo']['title'] if index?

      title = if page[:article] then page[:article]['title']
              elsif page[:template] == 'media' then c['media']['title']
              else c['pages'][page[:template]]['title']
              end
      "#{title} — #{c['site']['name']}"
    end

    def page_description
      return page[:article]['description'] if page[:article]

      c['seo']['description']
    end

    # Russian plural: plural_ru(3, %w[поставщик поставщика поставщиков]) -> "поставщика"
    def plural_ru(n, forms)
      mod10 = n % 10
      mod100 = n % 100
      return forms[0] if mod10 == 1 && mod100 != 11
      return forms[1] if (2..4).cover?(mod10) && !(12..14).cover?(mod100)

      forms[2]
    end

    MONTHS_RU = %w[января февраля марта апреля мая июня июля августа сентября октября ноября декабря].freeze

    # "2026-12-04" -> "4 декабря 2026"
    def ru_date(iso)
      y, m, d = iso.to_s.split('-').map(&:to_i)
      "#{d} #{MONTHS_RU[m - 1]} #{y}"
    end

    # Any page link from VK Видео / Rutube / YouTube -> embeddable player URL.
    # Already-embed links are kept; unknown links are returned as is (and reported by the build).
    def video_embed_url(url)
      u = url.to_s.strip
      case u
      when %r{youtube(?:-nocookie)?\.com/embed/([\w-]{6,})}, %r{youtube\.com/(?:watch\?(?:.*&)?v=|shorts/|live/)([\w-]{6,})}, %r{youtu\.be/([\w-]{6,})}
        "https://www.youtube-nocookie.com/embed/#{Regexp.last_match(1)}"
      when %r{rutube\.ru/(?:play/embed|video(?:/private)?|shorts)/([0-9a-f]{20,})}i
        "https://rutube.ru/play/embed/#{Regexp.last_match(1)}"
      when %r{runtime\.video\.cloud\.yandex\.net/player/video/([\w-]+)}
        "https://runtime.video.cloud.yandex.net/player/video/#{Regexp.last_match(1)}?autoplay=0&mute=0"
      when %r{(?:vk\.com|vkvideo\.ru)/video_ext\.php}
        u
      when %r{(?:vk\.com|vkvideo\.ru)/(?:.*[?&/]z=)?video(-?\d+)_(\d+)}
        "https://vk.com/video_ext.php?oid=#{Regexp.last_match(1)}&id=#{Regexp.last_match(2)}&hd=2"
      else
        u
      end
    end

    def video_embed_known?(url)
      video_embed_url(url).match?(%r{\Ahttps://(www\.youtube-nocookie\.com/embed/|rutube\.ru/play/embed/|runtime\.video\.cloud\.yandex\.net/player/video/|vk\.com/video_ext\.php|vkvideo\.ru/video_ext\.php)})
    end

    # Image under public/ that really exists (Figma exports may be missing).
    def public_asset?(path)
      !blank?(path) && File.exist?(File.join(PUBLIC, path.to_s.sub(%r{\A/}, '')))
    end

    def blank?(value)
      value.nil? || value.to_s.strip.empty?
    end

    def json_ld
      org = {
        '@context' => 'https://schema.org',
        '@type' => 'Organization',
        'name' => c['site']['name'],
        'url' => abs_url('/'),
        'description' => c['seo']['description']
      }
      org['logo'] = abs_url(c['seo']['logo']) unless blank?(c['seo']['logo'])
      unless blank?(c['footer']['phone_tel'])
        org['contactPoint'] = {
          '@type' => 'ContactPoint',
          'telephone' => c['footer']['phone_tel'],
          'contactType' => 'customer support',
          'availableLanguage' => 'Russian'
        }
      end
      JSON.generate(org).gsub('</', '<\/')
    end

    # Inline SVG icons (decorative, aria-hidden).
    def icon(name)
      paths = {
        'search' => '<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>',
        'arrow'  => '<path d="M5 12h14"/><path d="m13 6 6 6-6 6"/>',
        'close'  => '<path d="M6 6l12 12"/><path d="M18 6 6 18"/>',
        'phone'  => '<path d="M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2"/>',
        'chat'   => '<path d="M21 11.5a8.5 8.5 0 0 1-12.6 7.4L3 20l1.2-5.1A8.5 8.5 0 1 1 21 11.5Z"/>',
        'filter' => '<path d="M3 5h18l-7 8.5V19l-4 2v-7.5Z"/>',
        'arrow-down-right' => '<path d="M7 7l10 10"/><path d="M17 8v9H8"/>',
        'arrow-left' => '<path d="M19 12H5"/><path d="m11 18-6-6 6-6"/>',
        'play' => '<path d="M8 5.5v13l11-6.5Z" fill="currentColor" stroke="none"/>',
        'chevron-down' => '<path d="m6 9 6 6 6-6"/>',
        'chevron-left' => '<path d="m15 6-6 6 6 6"/>',
        'chevron-right' => '<path d="m9 6 6 6-6 6"/>',
        'map-pin' => '<path d="M12 21s-6.5-5.6-6.5-11a6.5 6.5 0 0 1 13 0c0 5.4-6.5 11-6.5 11Z"/><circle cx="12" cy="10" r="2.4"/>',
        'star' => '<path d="m12 3.5 2.6 5.4 5.9.8-4.3 4.1 1 5.8-5.2-2.8-5.2 2.8 1-5.8-4.3-4.1 5.9-.8Z"/>',
        'layers' => '<path d="m12 3 9 5-9 5-9-5Z"/><path d="m3 13 9 5 9-5"/>',
        'truck' => '<path d="M2 6h11v10H2Z"/><path d="M13 9h4l3 3v4h-7"/><circle cx="7" cy="17.5" r="1.8"/><circle cx="16.5" cy="17.5" r="1.8"/>',
        'info' => '<circle cx="12" cy="12" r="9"/><path d="M12 11v5"/><path d="M12 8h.01"/>',
        'box' => '<path d="m12 3 8 4.5v9L12 21l-8-4.5v-9Z"/><path d="m4 7.5 8 4.5 8-4.5"/><path d="M12 12v9"/>',
        'calendar' => '<rect x="4" y="5" width="16" height="15" rx="2"/><path d="M4 10h16"/><path d="M8 3v4"/><path d="M16 3v4"/>',
        'mail' => '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="m3 7 9 6 9-6"/>',
        'globe' => '<circle cx="12" cy="12" r="9"/><path d="M3 12h18"/><path d="M12 3a14 14 0 0 1 0 18"/><path d="M12 3a14 14 0 0 0 0 18"/>'
      }
      %(<svg class="icon" viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="currentColor" ) +
        %(stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">#{paths.fetch(name)}</svg>)
    end
  end

  module_function

  def build(quiet: false)
    # Load and validate everything first: a data error must not wipe the current dist/.
    content = YAML.safe_load(File.read(CONTENT), permitted_classes: [], aliases: true)
    content['site']['url'] = ENV['PACKLINK_SITE_URL'] unless ENV['PACKLINK_SITE_URL'].to_s.empty?
    content['catalog'] = Catalog.load
    content['media'] = YAML.safe_load(File.read(MEDIA), permitted_classes: [], aliases: true)
    apply_consent!(content['media'])
    content['articles'] = YAML.safe_load(File.read(ARTICLES), permitted_classes: [], aliases: true)
    pages = PAGES.dup + content['articles']['articles'].map do |a|
      { template: 'article', path: "/media/#{a['slug']}/", out: "media/#{a['slug']}/index.html", article: a }
    end

    FileUtils.rm_rf(Dir.glob(File.join(DIST, '*')))
    FileUtils.mkdir_p(File.join(DIST, 'assets'))
    copy_public
    assets = build_assets
    FileUtils.mkdir_p(File.join(DIST, 'data'))
    File.write(File.join(DIST, 'data', 'catalog.json'), JSON.pretty_generate(content['catalog']))

    layout = File.join(SRC, 'templates', 'layout.html.erb')
    pages.each do |page|
      view = View.new(content, page, assets)
      body = view.render_file(File.join(SRC, 'templates', 'pages', "#{page[:template]}.html.erb"))
      html = view.render_file(layout, body: body)
      out = File.join(DIST, page[:out])
      FileUtils.mkdir_p(File.dirname(out))
      File.write(out, html)
    end

    write_seo_files(content, pages)
    report(content) unless quiet
  end

  # Interviews show real people: without a recorded consent date they are not published.
  # Local preview (ruby serve.rb sets PACKLINK_PREVIEW=1) keeps them, marked, so the layout can be reviewed.
  def apply_consent!(media)
    preview = ENV['PACKLINK_PREVIEW'] == '1'
    list = media['interviews'] || []
    # consent: "pending" = согласие запрашивается, интервью публикуется с пометкой и ссылкой на источник
    list.each do |iv|
      iv['pending'] = iv['consent'].to_s.strip.downcase == 'pending'
      iv['no_consent'] = iv['consent'].to_s.strip.empty?
    end
    @hidden_interviews = list.select { |iv| iv['no_consent'] }.map { |iv| iv['person'] }
    media['interviews'] = list.reject { |iv| iv['no_consent'] } unless preview
  end

  def hidden_interviews
    @hidden_interviews || []
  end

  def copy_public
    return unless Dir.exist?(PUBLIC)

    Dir.glob(File.join(PUBLIC, '**', '*')).each do |src|
      next if File.directory?(src) || File.basename(src) == '.gitkeep'

      dest = File.join(DIST, src.sub("#{PUBLIC}/", ''))
      FileUtils.mkdir_p(File.dirname(dest))
      FileUtils.cp(src, dest)
    end
  end

  # Concatenate CSS into one file, copy JS; return cache-busted URLs.
  def build_assets
    css = STYLES.map do |name|
      "/* ---- #{name}.css ---- */\n" + File.read(File.join(SRC, 'styles', "#{name}.css"))
    end.join("\n")
    js = File.read(File.join(SRC, 'scripts', 'main.js'))
    calc_js = File.read(File.join(SRC, 'scripts', 'calculator.js'))
    sup_js = File.read(File.join(SRC, 'scripts', 'suppliers.js'))

    File.write(File.join(DIST, 'assets', 'styles.css'), css)
    File.write(File.join(DIST, 'assets', 'main.js'), js)
    File.write(File.join(DIST, 'assets', 'calculator.js'), calc_js)
    File.write(File.join(DIST, 'assets', 'suppliers.js'), sup_js)

    {
      css: "/assets/styles.css?v=#{Digest::MD5.hexdigest(css)[0, 8]}",
      js: "/assets/main.js?v=#{Digest::MD5.hexdigest(js)[0, 8]}",
      calc_js: "/assets/calculator.js?v=#{Digest::MD5.hexdigest(calc_js)[0, 8]}",
      sup_js: "/assets/suppliers.js?v=#{Digest::MD5.hexdigest(sup_js)[0, 8]}"
    }
  end

  def write_seo_files(content, pages = PAGES)
    base = content['site']['url'].to_s.chomp('/')
    File.write(File.join(DIST, 'robots.txt'), "User-agent: *\nAllow: /\n\nSitemap: #{base}/sitemap.xml\n")

    urls = pages.reject { |p| p[:noindex] }.map { |p| "  <url><loc>#{base}#{p[:path]}</loc></url>" }.join("\n")
    File.write(File.join(DIST, 'sitemap.xml'), <<~XML)
      <?xml version="1.0" encoding="UTF-8"?>
      <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
      #{urls}
      </urlset>
    XML
  end

  def report(content)
    todos = File.readlines(CONTENT).count { |l| l.include?('TODO') }
    puts "Built #{Dir.glob(File.join(DIST, "**", "index.html")).size} pages -> #{DIST}"
    puts "Open TODOs in content.yml: #{todos}"
    if hidden_interviews.any?
      where = ENV['PACKLINK_PREVIEW'] == '1' ? 'показаны только в локальном предпросмотре' : 'НЕ попали на сайт'
      puts "WARNING: нет согласия спикера (media.yml: consent) — #{where}: #{hidden_interviews.join(', ')}"
    end
    stats = content['catalog']['stats']
    puts "Catalog: #{stats['suppliers']} suppliers, #{stats['offers']} offers " \
         "(#{stats['offers_with_price']} with price, #{stats['suppliers_todo']} suppliers with TODO) -> /data/catalog.json"
    puts 'WARNING: site.url is a placeholder (TODO: real domain)' if content['site']['url'].to_s.include?('.example')
    view = View.new(content, PAGES.first, {})
    (content['media']['interviews'] || []).each do |iv|
      v = iv['video'].to_s
      next if v.empty? || v.match?(/\.(mp4|webm)(\?|\z)/) || view.video_embed_known?(v)

      puts "WARNING: media.yml: unknown video link for «#{iv['person']}»: #{v} (use VK Видео, Rutube or YouTube)"
    end
  end
end

Packlink.build if $PROGRAM_NAME == __FILE__
