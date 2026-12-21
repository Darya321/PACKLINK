#!/usr/bin/env ruby
# frozen_string_literal: true

# Standalone API for production-like runs behind a reverse proxy that serves dist/ and forwards /api/ here.
# Run: ruby api.rb   (PORT=4001 by default, listens on 127.0.0.1 only)

require 'webrick'
require_relative 'api/subscribe'

server = WEBrick::HTTPServer.new(Port: (ENV['PORT'] || 4001).to_i, BindAddress: '127.0.0.1', AccessLog: [],
                                 Logger: WEBrick::Log.new($stderr, WEBrick::Log::WARN))
Packlink::Subscribe.mount(server)
trap('INT') { server.shutdown }
trap('TERM') { server.shutdown }
puts 'PACKLINK API: /api/subscribe'
server.start
