# typed: strict

require "json"
require "socket"
require "uri"
require "sorbet-runtime"
require_relative "installation_paths"

module Mochi
  class DevServer
    extend T::Sig
    INSPECTOR_HOST_FILE = T.let("mochi-inspector.js", String)
    MANIFEST_FILE = T.let("mochi-manifest.json", String)
    DEFAULT_PORT = T.let(27_490, Integer)

    sig { returns(T::Hash[String, String]) }; attr_reader :route_mappings
    sig { params(installation_paths: T.nilable(InstallationPaths)).void }
    def initialize(installation_paths = nil)
      @installation_paths = T.let(installation_paths, T.nilable(InstallationPaths))
      @route_mappings = T.let({}, T::Hash[String, String])
      @inspector_host = T.let(nil, T.nilable(String))
      @inspector_host_resolved = T.let(false, T::Boolean)
      @server = T.let(nil, T.nilable(TCPServer))
    end

    sig { params(config_path: String).void }
    def load_config(config_path)
      unless File.exist?(config_path)
        puts("No config file found at #{config_path}, using defaults")
        return
      end
      puts("Loading config from '#{config_path}'")
      config = JSON.parse(File.read(config_path))
      raise TypeError, "config must be a mapping" unless config.is_a?(Hash)
      raw_routes = config["routes"]
      if !raw_routes.nil? && !raw_routes.is_a?(Hash)
        raise TypeError, "routes must be a mapping"
      end
      routes = T.let(raw_routes, T.nilable(T::Hash[String, T.untyped]))
      routes&.each do |path, file|
        raise TypeError, "route file must be a string" unless file.is_a?(String)
        @route_mappings[path] = file
      end
      puts("Loaded #{@route_mappings.length} route mapping(s) from config:")
      @route_mappings.each { |path, file| puts("  #{path} -> #{file}") }
    rescue StandardError => exception
      puts("Warning: Could not parse config file: #{exception.message}")
    end

    sig { params(file_path: String).returns(String) }
    def content_type(file_path)
      {
        ".html" => "text/html", ".js" => "application/javascript", ".wasm" => "application/wasm",
        ".css" => "text/css", ".json" => "application/json", ".png" => "image/png",
        ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg", ".gif" => "image/gif",
        ".webp" => "image/webp", ".avif" => "image/avif", ".svg" => "image/svg+xml",
        ".ico" => "image/x-icon", ".mp4" => "video/mp4", ".mp4v" => "video/mp4",
        ".mpg4" => "video/mp4", ".webm" => "video/webm", ".woff" => "font/woff",
        ".woff2" => "font/woff2", ".ttf" => "font/ttf", ".xml" => "application/xml",
        ".txt" => "text/plain"
      }.fetch(File.extname(file_path).downcase, "application/octet-stream")
    end

    sig { params(root_dir: String, uri_path: String).returns(T.nilable(String)) }
    def resolve_served_path(root_dir, uri_path)
      root = File.expand_path(root_dir)
      relative = uri_path.sub(/\A\/+/, "")
      candidate = File.expand_path(relative, root)
      return candidate if candidate == root
      candidate.start_with?(root + File::SEPARATOR) ? candidate : nil
    end

    sig { params(body: String).returns(String) }
    def manifest_response_body(body)
      return body unless inspector_host
      parsed = JSON.parse(body)
      return body unless parsed.is_a?(Hash) && !parsed.key?("inspector_host")
      parsed["inspector_host"] = INSPECTOR_HOST_FILE
      JSON.generate(parsed)
    rescue StandardError
      body
    end

    sig { params(root_dir: String, method: String, uri_path: String).returns([Integer, String, String]) }
    def response(root_dir, method, uri_path)
      unless method == "GET"
        return [404, "text/plain", "Error: No handler for #{method} #{uri_path}"]
      end
      if (mapped = @route_mappings[uri_path])
        mapped_path = File.join(root_dir, mapped)
        return [200, content_type(mapped_path), File.binread(mapped_path)] if File.file?(mapped_path)
      end
      if uri_path == "/"
        index = File.join(root_dir, "index.html")
        return [200, content_type(index), File.binread(index)] if File.file?(index)
        return [200, "text/plain", "Mochi Dev Server is running."]
      end
      if uri_path == "/#{MANIFEST_FILE}"
        manifest = File.join(root_dir, MANIFEST_FILE)
        return [200, content_type(manifest), manifest_response_body(File.read(manifest))] if File.file?(manifest)
      end
      if uri_path == "/#{INSPECTOR_HOST_FILE}"
        bundled = File.join(root_dir, INSPECTOR_HOST_FILE)
        candidate = File.file?(bundled) ? bundled : inspector_host
        return [200, "application/javascript", File.read(candidate)] if candidate && File.file?(candidate)
      end
      if (path = resolve_served_path(root_dir, uri_path)) && File.file?(path)
        return [200, content_type(path), File.binread(path)]
      end
      [404, "text/plain", "Error: No handler for GET #{uri_path}"]
    rescue StandardError => exception
      [500, "text/plain", "Error: #{exception.message}"]
    end

    sig { params(root_dir: String, config_path: String, port: Integer).void }
    def start(root_dir, config_path, port = DEFAULT_PORT)
      load_config(config_path)
      server = TCPServer.new("0.0.0.0", port)
      @server = server
      address = server.addr
      puts("Mochi Dev Server listening on http://#{address[3]}:#{address[1]} with root dir '#{root_dir}'")
      $stdout.flush
      begin
        loop do
          client = T.let(nil, T.nilable(TCPSocket))
          begin
            client = server.accept
            serve_connection(client, root_dir)
          rescue IOError, SystemCallError => exception
            break if server.closed?
            warn("Mochi dev server connection failed: #{exception.message}")
          ensure
            if client
              begin
                client.close
              rescue IOError, SystemCallError
                nil
              end
            end
          end
        end
      ensure
        begin
          server.close unless server.closed?
        rescue IOError, SystemCallError
          nil
        end
        @server = nil if @server.equal?(server)
      end
    end

    sig { void }
    def stop
      server = @server
      return unless server
      server.close unless server.closed?
    rescue IOError, SystemCallError
      nil
    end

    private

    sig { returns(T.nilable(String)) }
    def inspector_host
      return @inspector_host if @inspector_host_resolved
      @inspector_host_resolved = true
      @inspector_host = (@installation_paths || InstallationPaths.new).inspector_host
    rescue StandardError => exception
      puts("Warning: inspector host unavailable: #{exception.message}")
      @inspector_host = nil
    end

    sig { params(client: TCPSocket).void }
    def write_bad_request(client)
      client.write("HTTP/1.1 400 Bad Request\r\nServer: mochi-dev-server\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
    end

    sig { params(client: TCPSocket, root_dir: String).void }
    def serve_connection(client, root_dir)
      raw_request = client.gets
      return unless raw_request

      request = raw_request.chomp
      if request.empty?
        write_bad_request(client)
        return
      end

      parts = request.split(" ", -1)
      method = parts[0]
      target = parts[1]
      version = parts[2]
      if parts.length != 3 || method.nil? || target.nil? || version.nil? ||
          !/\A[A-Za-z]+\z/.match?(method) || target.empty? || target.include?("\0") ||
          !/\AHTTP\/\d+\.\d+\z/.match?(version)
        write_bad_request(client)
        return
      end

      while (header = client.gets) && header != "\r\n" && header != "\n"
        next
      end

      parsed_path = URI.parse(target).path
      uri_path = parsed_path.nil? || parsed_path.empty? ? "/" : parsed_path
      puts("#{method} '#{target}'")
      $stdout.flush
      status, type, body = response(root_dir, method, uri_path)
      reason = status == 200 ? "OK" : status == 404 ? "Not Found" : "Internal Server Error"
      client.write("HTTP/1.1 #{status} #{reason}\r\n")
      client.write("Server: mochi-dev-server\r\nContent-Type: #{type}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n")
      client.write(body) unless body.empty?
    rescue URI::InvalidURIError
      write_bad_request(client)
    end
  end
end
