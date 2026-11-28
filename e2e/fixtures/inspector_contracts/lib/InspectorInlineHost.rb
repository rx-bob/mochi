class InspectorInlineHost
  @tag_name = "inspector-inline"

  # `display: contents` gives the host no box of its own, so getBoundingClientRect
  # reports 0x0 while the shadow child is what actually occupies space. The
  # inspector must fall back to the union of the visible shadow children.
  def css
    %Q{
      :host {
        display: contents;
      }
      .inline-box {
        display: block;
        box-sizing: border-box;
        width: 240px;
        height: 96px;
        padding: 8px;
        border: 1px solid #cbd5e1;
        background: #ffffff;
      }
      .inline-label {
        display: block;
        height: 18px;
        font: 600 12px/18px system-ui, sans-serif;
      }
    }
  end

  def html
    %Q{
      <div class="inline-box"><span class="inline-label">Inline host</span></div>
    }
  end
end
