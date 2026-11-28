class CoverageProbe
  @tag_name = "coverage-probe"
  @wheel_count
  @pointer_count
  @self_count

  def initialize
    @wheel_count = 0
    @pointer_count = 0
    @self_count = 0
  end

  def wheel_seen
    @wheel_count += 1
  end

  def pointer_seen
    @pointer_count += 1
  end

  def self_seen
    @self_count += 1
  end

  def html
    %Q{
      <div class="wheel-target" onwheel="{wheel_seen}">
        <span class="wheel-count">{@wheel_count}</span>
      </div>
      <div class="pointer-target" onpointermove="{pointer_seen}">
        <span class="pointer-count">{@pointer_count}</span>
      </div>
      <button class="self-button" onclick.self="{self_seen}">
        <span class="self-child">self child</span>
      </button>
      <span class="self-count">{@self_count}</span>
    }
  end
end

class CoverageRouteChild
  @tag_name = "coverage-route-child"
  @mount_count

  def initialize
    @mount_count = 0
  end

  def mounted
    @mount_count += 1
  end

  def html
    %Q{
      <span class="route-child">route child</span>
      <span class="route-mount">{@mount_count}</span>
    }
  end
end

class CoverageRouteRoot
  @tag_name = "coverage-route-root"
  @screen

  def initialize
    @screen = "home"
  end

  def mounted
    Mochi.route_subscribe
  end

  def on_route(payload)
    @screen = payload["path"] == "/coverage-route-child" ? "child" : "home"
  end

  def go
    Mochi.navigate("/coverage-route-child")
  end

  def html
    %Q{
      <button class="route-go" onclick="{go}">Route child</button>
      <span class="route-screen">{@screen}</span>
      {if @screen == "child"}
        <coverage-route-child></coverage-route-child>
      {end}
    }
  end
end
