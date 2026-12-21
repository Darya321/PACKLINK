#!/usr/bin/env ruby
# frozen_string_literal: true

# Dev server: builds the site, serves dist/ and rebuilds when sources change.
# Run: ruby serve.rb   (PORT=4000 by default)
# Note: on Ruby 3+ WEBrick is a separate gem: `gem install webrick`.

require 'webrick'
ENV['PACKLINK_PREVIEW'] = '1' # local preview: show interviews without consent (marked)
require_relative 'build'
require_relative 'api/subscribe'

port = (ENV['PORT'] || 4000).to_i
watch_glob = File.join(Packlink::ROOT, '{content,src,public,data,db}', '**', '*')
latest_mtime = -> { Dir.glob(watch_glob).map { |f| File.mtime(f) }.max }

Packlink.build
last_build = latest_mtime.call

rebuild_if_changed = lambda do |_req, _res|
  now = latest_mtime.call
  next unless now && now > last_build

  last_build = now
  begin
    Packlink.build(quiet: true)
    puts "[#{Time.now.strftime('%H:%M:%S')}] rebuilt"
  rescue StandardError, SyntaxError => e
    warn "Build failed: #{e.class}: #{e.message}"
  end
end

server = WEBrick::HTTPServer.new(
  Port: port,
  BindAddress: '127.0.0.1',
  DocumentRoot: Packlink::DIST,
  AccessLog: [],
  Logger: WEBrick::Log.new($stderr, WEBrick::Log::WARN),
  RequestCallback: rebuild_if_changed
)

Packlink::Subscribe.mount(server)

trap('INT') { server.shutdown }
trap('TERM') { server.shutdown }
puts "PACKLINK dev server: http://localhost:#{port}"
server.start
