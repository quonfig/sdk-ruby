# frozen_string_literal: true

require 'socket'
require 'stringio'
require 'webrick'

module QuonfigTestSupport
  # Local HTTP server that answers 200 to every request, discards the body and
  # counts the POSTs it received. Used as the telemetry endpoint by the golden
  # corpus replay (test/golden) and the bench runner (bench/run.rb): the
  # client's own telemetry reporter posts here, at default settings.
  class TelemetryCountSink
    attr_reader :port

    def self.start
      new.tap(&:start)
    end

    def initialize
      @posts = 0
      @mutex = Mutex.new
      @server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1',
                                        Logger: WEBrick::Log.new(StringIO.new), AccessLog: [])
      @server.mount_proc('/') do |req, res|
        @mutex.synchronize { @posts += 1 } if req.request_method == 'POST'
        res.status = 200
        res['Content-Type'] = 'application/json'
        res.body = '{}'
      end
      @port = @server.config[:Port]
    end

    def start
      @thread = Thread.new { @server.start }
      100.times do
        break if open?

        sleep 0.02
      end
    end

    def url
      "http://127.0.0.1:#{@port}"
    end

    def posts
      @mutex.synchronize { @posts }
    end

    def stop
      @server.shutdown
      @thread&.join(1)
    end

    private

    def open?
      TCPSocket.new('127.0.0.1', @port).tap(&:close)
      true
    rescue StandardError
      false
    end
  end
end
