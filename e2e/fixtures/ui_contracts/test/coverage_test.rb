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
