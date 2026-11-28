Mochi::Test.test("coverage contract records mount, handlers, branches, rows, and a declared child event") do
  mount "nested-form-root"
  wait_for_settled
  assert_value "[data-field='a'] field-editor >>> .draft", "Alpha"
  fill "[data-field='a'] field-editor >>> .draft", "covered"
  assert_text ".last", "g1:a:0:0:covered"
  click ".toggle"
  assert_text ".closed", "Form closed"
  click ".toggle"
  wait_for_settled
  assert_value "[data-field='a'] field-editor >>> .draft", "Alpha"

end

Mochi::Test.test("coverage probe records wheel, pointer, and self handlers") do
  mount "coverage-probe"
  wait_for_settled
  dispatch ".wheel-target", "wheel", {"deltaY" => 120}
  dispatch ".pointer-target", "pointermove", {"clientX" => 10, "clientY" => 10}
  click ".self-button"
  click ".self-child"
  wait_for_settled
  assert_text ".wheel-count", "1"
  assert_text ".pointer-count", "1"
  assert_text ".self-count", "1"
end

Mochi::Test.test("coverage route shell mounts a child indirectly") do
  mount "coverage-route-root"
  wait_for_settled
  assert_text ".route-screen", "home"
  click ".route-go"
  wait_for_settled
  assert_text ".route-screen", "child"
  assert_text "coverage-route-child >>> .route-child", "route child"
end
