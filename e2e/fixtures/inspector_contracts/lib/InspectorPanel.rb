class InspectorPanel
  @tag_name = "inspector-panel"

  def css
    %Q{
      :host {
        display: block;
        padding: 8px;
        border: 1px solid #cbd5e1;
        background: #ffffff;
      }
      .panel-title {
        display: block;
        height: 18px;
        margin: 0 0 6px;
        font: 600 12px/18px system-ui, sans-serif;
      }
    }
  end

  def html
    %Q{
      <span class="panel-title">Panel</span>
      <inspector-leaf label="Leaf"></inspector-leaf>
    }
  end
end
