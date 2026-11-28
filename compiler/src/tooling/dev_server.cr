require "http/server"
require "json"
require "./installation_paths"

class DevServer
  INSPECTOR_HOST_FILE = "mochi-inspector.js"
  MANIFEST_FILE       = "mochi-manifest.json"
  DEFAULT_PORT        = 27490

  property route_mappings : Hash(String, String)

  @inspector_host : String?
  @inspector_host_resolved : Bool

  def initialize(@installation_paths : InstallationPaths? = nil)
    @route_mappings = {} of String => String
    @inspector_host = nil
    @inspector_host_resolved = false
  end

  def load_config(config_path : String)
    if File.exists?(config_path)
      puts "Loading config from '#{config_path}'"
      begin
        config_content = File.read(config_path)
        json = JSON.parse(config_content)

        if routes = json["routes"]?
          routes.as_h.each do |path, file|
            @route_mappings[path] = file.as_s
          end
        end

        puts "Loaded #{@route_mappings.size} route mapping(s) from config:"
        @route_mappings.each do |path, file|
          puts "  #{path} -> #{file}"
        end
      rescue ex
        puts "Warning: Could not parse config file: #{ex.message}"
      end
    else
      puts "No config file found at #{config_path}, using defaults"
    end
  end

  def get(wanted_uri : String, context : HTTP::Server::Context) : Bool
    return context.request.method == "GET" && context.request.uri.path == wanted_uri
  end

  def reply_with_file(context : HTTP::Server::Context, path : String, content_type : String)
    content = File.read(path)
    context.response.content_type = content_type
    context.response.print content
  end

  def reply_with_text(context : HTTP::Server::Context, content : String)
    context.response.content_type = "text/plain"
    context.response.print content
  end

  def get_content_type(file_path : String) : String
    extension = File.extname(file_path).downcase
    case extension
    when ".html"
      "text/html"
    when ".js"
      "application/javascript"
    when ".wasm"
      "application/wasm"
    when ".css"
      "text/css"
    when ".json"
      "application/json"
    # image formats
    when ".png"
      "image/png"
    when ".jpg", ".jpeg"
      "image/jpeg"
    when ".gif"
      "image/gif"
    when ".webp"
      "image/webp"
    when ".avif"
      "image/avif"
    when ".svg"
      "image/svg+xml"
    when ".ico"
      "image/x-icon"
    # video formats
    when ".mp4", ".mp4v", ".mpg4"
      "video/mp4"
    when ".webm"
      "video/webm"
    # font formats
    when ".woff"
      "font/woff"
    when ".woff2"
      "font/woff2"
    when ".ttf"
      "font/ttf"
    # other
    when ".xml"
      "application/xml"
    when ".txt"
      "text/plain"
    else
      "application/octet-stream"
    end
  end

  # Resolves a request path inside `root_dir`, or nil when the path would
  # escape the served root. `File.join` alone keeps `..` segments, so a raw
  # request such as `/../secret.txt` would otherwise read files beside the
  # bundle.
  def resolve_served_path(root_dir : String, uri_path : String) : String?
    root = File.expand_path(root_dir)
    # Request paths are absolute; drop the leading slash so they resolve
    # relative to the served root rather than the filesystem root.
    relative = uri_path.sub(/\A\/+/, "")
    candidate = File.expand_path(relative, root)
    return candidate if candidate == root
    return nil unless candidate.starts_with?(root + File::SEPARATOR)
    candidate
  end

  def serve_file(context : HTTP::Server::Context, root_dir : String, uri_path : String) : Bool
    file_path = resolve_served_path(root_dir, uri_path)
    return false unless file_path

    if File.exists?(file_path) && File.file?(file_path)
      content_type = get_content_type(file_path)
      reply_with_file(context, file_path, content_type)
      return true
    end

    false
  end

  # The optional inspector runtime for development bundles. Resolution failures
  # are reported once and then ignored: a missing development-only file must
  # never stop the dev server.
  def inspector_host : String?
    return @inspector_host if @inspector_host_resolved
    @inspector_host_resolved = true
    @inspector_host = (@installation_paths || InstallationPaths.new).inspector_host
  rescue ex
    puts "Warning: inspector host unavailable: #{ex.message}"
    @inspector_host = nil
  end

  # Adds the inspector advertisement to a manifest served by the dev server.
  # `mochi dev` always has the runtime available, so a bundle built without
  # `--inspector` still enables it for development.
  def manifest_response_body(body : String) : String
    return body unless inspector_host
    parsed = JSON.parse(body)
    return body unless parsed.as_h?
    object = parsed.as_h
    return body if object.has_key?("inspector_host")
    object["inspector_host"] = JSON::Any.new(INSPECTOR_HOST_FILE)
    object.to_json
  rescue
    body
  end

  # Serves the built manifest with the dev-server inspector advertisement in
  # the response only. The bundle on disk is never rewritten.
  def serve_manifest(context : HTTP::Server::Context, root_dir : String) : Bool
    file_path = File.join(root_dir, MANIFEST_FILE)
    return false unless File.file?(file_path)
    context.response.content_type = get_content_type(file_path)
    context.response.print manifest_response_body(File.read(file_path))
    true
  end

  # Prefers the bundle's own inspector copy and falls back to the installed
  # development runtime, so no inspector build is required for `mochi dev`.
  def serve_inspector_host(context : HTTP::Server::Context, root_dir : String) : Bool
    bundled = File.join(root_dir, INSPECTOR_HOST_FILE)
    candidate : String? = File.file?(bundled) ? bundled : inspector_host
    return false unless candidate && File.file?(candidate)
    reply_with_file(context, candidate, "application/javascript")
    true
  end

  def build_server(root_dir : String) : HTTP::Server
    HTTP::Server.new do |context|
      handle(context, root_dir)
    end
  end

  def handle(context : HTTP::Server::Context, root_dir : String) : Nil
    method = context.request.method
    uri = context.request.uri

    puts "#{method} '#{uri}'"

    context.response.headers["Server"] = "mochi-dev-server"

    replied = false

    # Check custom route mappings from config
    if method == "GET" && @route_mappings.has_key?(uri.path.to_s)
      file_name = @route_mappings[uri.path.to_s]
      file_path = File.join(root_dir, file_name)

      if File.exists?(file_path)
        content_type = get_content_type(file_path)
        reply_with_file(context, file_path, content_type)
        replied = true
      end
    end

    # Handle root special
    if !replied && get("/", context)
      index_html_file = "#{root_dir}/index.html"

      if File.exists?(index_html_file)
        content_type = get_content_type(index_html_file)
        reply_with_file(context, index_html_file, content_type)
      else
        reply_with_text(context, "Mochi Dev Server is running.")
      end
      replied = true
    end

    # Serve the manifest with the development inspector advertisement
    if !replied && method == "GET" && uri.path.to_s == "/#{MANIFEST_FILE}"
      replied = serve_manifest(context, root_dir)
    end

    # Serve the development inspector runtime when the bundle has none
    if !replied && method == "GET" && uri.path.to_s == "/#{INSPECTOR_HOST_FILE}"
      replied = serve_inspector_host(context, root_dir)
    end

    # Dynamically serve any file based on URI path
    if !replied && method == "GET"
      replied = serve_file(context, root_dir, uri.path.to_s)
    end

    if !replied
      context.response.status = HTTP::Status::NOT_FOUND
      context.response.content_type = "text/plain"
      context.response.print "Error: No handler for #{method} #{uri}"
    end
  end

  def start(root_dir : String, config_path : String, port : Int32 = DEFAULT_PORT)
    load_config(config_path)

    server = build_server(root_dir)

    address = server.bind_tcp port
    puts "Mochi Dev Server listening on http://#{address} with root dir '#{root_dir}'"
    server.listen
  end
end
