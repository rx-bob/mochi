class InspectorFixtureRoot
  @tag_name = "inspector-fixture-root"

  def css
    %Q{
      @import "./styles/fixture.css";
      :host {
        display: block;
        position: fixed;
        inset: 0;
        background: #f8fafc;
        color: #0f172a;
      }
      .frame {
        position: absolute;
        inset: 0;
      }
      .slot-panel {
        position: absolute;
        left: 24px;
        top: 64px;
        width: 320px;
      }
      .slot-siblings {
        position: absolute;
        left: 380px;
        top: 64px;
        display: flex;
        gap: 12px;
      }
      .slot-inline {
        position: absolute;
        left: 24px;
        top: 300px;
      }
    }
  end

  def html
    %Q{
      <div class="frame">
        <div class="slot-panel"><inspector-panel></inspector-panel></div>
        <div class="slot-siblings">
          <inspector-sibling id="sibling-alpha" label="Alpha"></inspector-sibling>
          <inspector-sibling id="sibling-bravo" label="Bravo"></inspector-sibling>
          <inspector-sibling id="sibling-charlie" label="Charlie"></inspector-sibling>
          <inspector-sibling id="sibling-delta" label="Delta"></inspector-sibling>
        </div>
        <div class="slot-inline"><inspector-inline></inspector-inline></div>
      </div>
    }
  end
end
