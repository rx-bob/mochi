namespace vm_host_native_test;

import goosetest;
import vm;

fn test_clock_capability_inside_vm(t: goosetest::Test&) {
    vm::abi_open();
    let args: vm::MrbValue[1] = [vm::mrb_nil()];
    let value = vm::host_sync_method("time_now", args[..0]);
    let milliseconds, ok = vm::num_integer_value(vm::g_abi_scratch, vm::g_abi_pool, value);
    t.assert_true(ok && milliseconds > 0);
    vm::abi_close();
}
