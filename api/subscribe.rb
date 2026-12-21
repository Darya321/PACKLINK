# frozen_string_literal: true

# POST /api/subscribe — saves an e-mail for the «сообщить об открытии» list.
# Storage: storage/subscribers.csv (private: outside public/ and dist/, mode 0600).
# Only e-mail, UTC time and the page it came from are stored; addresses are never printed to logs.

require 'csv'
require 'json'
require 'time'
require 'fileutils'
require 'webrick'

module Packlink
  module Subscribe
    ROOT = File.expand_path('..', __dir__)
    FILE = ENV['PACKLINK_SUBSCRIBERS'] || File.join(ROOT, 'storage', 'subscribers.csv')
    HEADER = %w[email created_at source consent].freeze
    EMAIL_RE = /\A[A-Za-z0-9_\u0400-\u04FF][^@\s,;<>"']{0,63}@[A-Za-z0-9\u0400-\u04FF](?:[A-Za-z0-9\u0400-\u04FF.\-]{0,251})\.[A-Za-z\u0400-\u04FF]{2,}\z/.freeze
    MAX_BODY = 2048
    LIMIT = 10          # requests per IP per window
    WINDOW = 60         # seconds
    HITS = Hash.new { |h, k| h[k] = [] }
    LOCK = Mutex.new

    module_function

    def valid_email?(value)
      value.is_a?(String) && value.length <= 254 && value.match?(EMAIL_RE)
    end

    # Spreadsheet formula injection guard: a cell must not start with = + - @
    def safe_cell(value)
      value.to_s.match?(/\A[=+\-@\t\r]/) ? "'#{value}" : value.to_s
    end

    def rate_limited?(ip)
      LOCK.synchronize do
        now = Time.now.to_f
        HITS[ip].reject! { |t| now - t > WINDOW }
        return true if HITS[ip].size >= LIMIT

        HITS[ip] << now
        false
      end
    end

    # Returns :saved or :duplicate
    def save(email, source)
      email = email.strip.downcase
      FileUtils.mkdir_p(File.dirname(FILE))
      new_file = !File.exist?(FILE)
      File.open(FILE, File::RDWR | File::CREAT, 0o600) do |f|
        f.flock(File::LOCK_EX)
        existing = CSV.parse(f.read.to_s, headers: true).map { |r| r['email'] }
        return :duplicate if existing.include?(email)

        f.seek(0, IO::SEEK_END)
        f.write(CSV.generate_line(HEADER)) if new_file || f.size.zero?
        f.write(CSV.generate_line([safe_cell(email), Time.now.utc.iso8601, safe_cell(source), 'yes']))
        f.flush
      end
      File.chmod(0o600, FILE)
      :saved
    end

    # Same-origin only: a form on another site cannot subscribe someone else.
    def same_origin?(req)
      origin = req['Origin'] || req['Referer']
      return true if origin.nil? || origin.empty?

      URI.parse(origin).host.to_s.split(':').first == req.host.to_s
    rescue URI::InvalidURIError
      false
    end

    def respond(res, status, body)
      res.status = status
      res['Content-Type'] = 'application/json; charset=utf-8'
      res['Cache-Control'] = 'no-store'
      res.body = JSON.generate(body)
    end

    def handle(req, res)
      return respond(res, 405, ok: false, error: 'method') unless req.request_method == 'POST'
      return respond(res, 403, ok: false, error: 'origin') unless same_origin?(req)
      return respond(res, 413, ok: false, error: 'size') if req.body.to_s.bytesize > MAX_BODY
      return respond(res, 429, ok: false, error: 'rate') if rate_limited?(req.peeraddr[3])

      payload = begin
        JSON.parse(req.body.to_s)
      rescue JSON::ParserError
        nil
      end
      return respond(res, 400, ok: false, error: 'json') unless payload.is_a?(Hash)

      # Honeypot: real people never fill the hidden «website» field. Pretend success, store nothing.
      return respond(res, 200, ok: true) unless payload['website'].to_s.empty?
      return respond(res, 422, ok: false, error: 'consent') unless payload['consent'] == true
      return respond(res, 422, ok: false, error: 'email') unless valid_email?(payload['email'])

      source = payload['source'].to_s[0, 60].gsub(/[^\w\/\-.]/, '')
      save(payload['email'], source)
      # A duplicate gets the same answer, so the list cannot be probed for existing addresses.
      respond(res, 200, ok: true)
    rescue StandardError => e
      warn "subscribe failed: #{e.class}"
      respond(res, 500, ok: false, error: 'server')
    end

    def mount(server)
      server.mount_proc('/api/subscribe') { |req, res| handle(req, res) }
    end
  end
end
