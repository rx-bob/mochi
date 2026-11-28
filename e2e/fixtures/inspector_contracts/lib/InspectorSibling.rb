class InspectorSibling
  @tag_name = "inspector-sibling"
  prop :label, String, default: "sibling"

  def css
    %Q{
      :host {
        display: block;
        box-sizing: border-box;
        width: 180px;
        height: 96px;
        padding: 8px;
        border: 1px solid #cbd5e1;
        background: #ffffff;
      }
      .sibling-label {
        display: block;
        height: 18px;
        font: 600 12px/18px system-ui, sans-serif;
      }
      .sibling-note {
        display: block;
        height: 16px;
        font: 11px/16px system-ui, sans-serif;
        color: #475569;
      }
    }
  end

  def html
    %Q{
      <span class="sibling-label">{@label}</span>
      <span class="sibling-note">sibling card</span>
    }
  end
end
