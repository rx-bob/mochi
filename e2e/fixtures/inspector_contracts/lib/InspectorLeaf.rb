class InspectorLeaf
  @tag_name = "inspector-leaf"
  prop :label, String, default: "leaf"
  @clicks

  def initialize
    @clicks = 0
  end

  def css
    %Q{
      :host {
        display: block;
      }
      .leaf-button {
        display: block;
        width: 100%;
        height: 44px;
        margin: 0 0 4px;
        padding: 0;
        font: 600 12px/44px system-ui, sans-serif;
      }
      .leaf-label {
        display: block;
        height: 16px;
        font: 12px/16px system-ui, sans-serif;
        color: #475569;
      }
    }
  end

  def html
    %Q{
      <button class="leaf-button" onclick="{bump}">Clicks: {@clicks}</button>
      <span class="leaf-label">{@label}</span>
    }
  end

  def bump
    @clicks = @clicks + 1
  end
end
