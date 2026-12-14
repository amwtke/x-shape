# z19 统计：Linux 7.0 vs 5.11.4 模式计数

## 1. 基线

| 项 | 7.0 | 5.11.4 | 倍数 |
|---|---|---|---|
| .c+.h 文件数 | 63,048 | 51,234 | 1.23 |
| .c+.h 总行数 | 36,475,373 | 27,107,633 | 1.35 |
| 版本（Makefile） | 7.0.0 | 5.11.4 | |

两个树都没有构建产物（无 `.o`、`*.mod.c`、`*.ko`、`include/generated/`、`vmlinux`、`.config`）；脚本仍默认排除 `*.mod.c`。5.11.4 根目录多出一个 `xiaojin/`（个人笔记，无 .c/.h），统计时排除。两树都没有被修改。

归一化增长 = 计数倍数 / 1.346（总行数倍数）。

## 2. 完整表

| 家族 | 名字 | 7.0 | 5.11.4 | 增长 | 归一化增长 |
|---|---|---:|---:|---:|---:|
| 接口与注册 | ops_type_defs | 1,664 | 1,329 | 1.25 | 0.93 |
| 接口与注册 | ops_instances_const | 20,169 | 15,066 | 1.34 | 0.99 |
| 接口与注册 | ops_instances_nonconst | 1,568 | 1,729 | 0.91 | 0.67 |
| 接口与注册 | driver_boilerplate_macros | 7,577 | 5,577 | 1.36 | 1.01 |
| 接口与注册 | module_device_table | 9,698 | 6,831 | 1.42 | 1.06 |
| 接口与注册 | module_init | 3,070 | 3,128 | 0.98 | 0.73 |
| 接口与注册 | initcalls | 2,420 | 2,310 | 1.05 | 0.78 |
| 接口与注册 | export_symbol | 38,639 | 32,383 | 1.19 | 0.89 |
| 接口与注册 | export_symbol_ns | 1,990 | 63 | 31.59 | 23.47 |
| 接口与注册 | register_apis_distinct | 2,421 | 2,196 | 1.10 | 0.82 |
| 接口与注册 | weak_defaults | 962 | 514 | 1.87 | 1.39 |
| 接口与注册 | of_match_tables | 5,943 | 4,227 | 1.41 | 1.04 |
| 接口与注册 | acpi_match_tables | 596 | 427 | 1.40 | 1.04 |
| 接口与注册 | pci_id_tables | 1,013 | 973 | 1.04 | 0.77 |
| 接口与注册 | usb_id_tables | 426 | 391 | 1.09 | 0.81 |
| 生命周期 | devm_calls | 36,569 | 23,467 | 1.56 | 1.16 |
| 生命周期 | devm_apis_distinct | 395 | 294 | 1.34 | 1.00 |
| 生命周期 | kref_ops | 1,946 | 1,684 | 1.16 | 0.86 |
| 生命周期 | refcount_ops | 2,556 | 1,656 | 1.54 | 1.15 |
| 生命周期 | goto_stmts | 204,417 | 173,206 | 1.18 | 0.88 |
| 生命周期 | guard | 5,518 | 0 | 新 | 新 |
| 生命周期 | scoped_guard | 1,809 | 0 | 新 | 新 |
| 生命周期 | free_attr | 1,338 | 0 | 新 | 新 |
| 生命周期 | define_cleanup_classes | 259 | 0 | 新 | 新 |
| 生命周期 | container_of | 22,397 | 17,325 | 1.29 | 0.96 |
| 生命周期 | err_ptr | 16,233 | 11,143 | 1.46 | 1.08 |
| 生命周期 | is_err | 36,181 | 26,271 | 1.38 | 1.02 |
| 生命周期 | dev_err_probe | 7,987 | 277 | 28.83 | 21.43 |
| 生命周期 | eprobe_defer | 1,802 | 1,809 | 1.00 | 0.74 |
| 生命周期 | percpu_ref | 225 | 167 | 1.35 | 1.00 |
| 事件与钩子 | notifier_blocks | 580 | 536 | 1.08 | 0.80 |
| 事件与钩子 | notifier_register | 1,164 | 971 | 1.20 | 0.89 |
| 事件与钩子 | lsm_hook_defs | 273 | 234 | 1.17 | 0.87 |
| 事件与钩子 | security_call_sites | 784 | 680 | 1.15 | 0.86 |
| 事件与钩子 | nf_hooks | 87 | 90 | 0.97 | 0.72 |
| 事件与钩子 | trace_event_defs | 5,543 | 3,861 | 1.44 | 1.07 |
| 事件与钩子 | static_keys | 327 | 154 | 2.12 | 1.58 |
| 事件与钩子 | static_branch | 707 | 371 | 1.91 | 1.42 |
| 事件与钩子 | static_call | 134 | 34 | 3.94 | 2.93 |
| 异步 | work_init | 3,787 | 3,013 | 1.26 | 0.93 |
| 异步 | work_queue | 5,990 | 4,841 | 1.24 | 0.92 |
| 异步 | work_cancel_sync | 2,725 | 2,057 | 1.32 | 0.98 |
| 异步 | tasklet_legacy | 249 | 347 | 0.72 | 0.53 |
| 异步 | threaded_irq | 1,181 | 854 | 1.38 | 1.03 |
| 异步 | plain_irq | 3,076 | 2,861 | 1.08 | 0.80 |
| 异步 | timer_setup | 984 | 1,060 | 0.93 | 0.69 |
| 异步 | timer_sync_del | 1,169 | 1,187 | 0.98 | 0.73 |
| 异步 | hrtimer_init | 203 | 139 | 1.46 | 1.09 |
| 异步 | wait_event | 1,875 | 1,710 | 1.10 | 0.81 |
| 异步 | wake_up | 3,739 | 3,467 | 1.08 | 0.80 |
| 异步 | completion | 6,929 | 5,712 | 1.21 | 0.90 |
| 异步 | kthread | 470 | 400 | 1.18 | 0.87 |
| 并发 | rcu_read_lock | 4,844 | 3,783 | 1.28 | 0.95 |
| 并发 | rcu_dereference | 3,757 | 2,938 | 1.28 | 0.95 |
| 并发 | rcu_assign | 1,330 | 971 | 1.37 | 1.02 |
| 并发 | rcu_free | 1,361 | 996 | 1.37 | 1.02 |
| 并发 | rcu_annotation | 1,421 | 1,029 | 1.38 | 1.03 |
| 并发 | seq_retry | 371 | 330 | 1.12 | 0.84 |
| 并发 | mutex_lock | 24,157 | 21,626 | 1.12 | 0.83 |
| 并发 | spin_lock | 38,737 | 38,860 | 1.00 | 0.74 |
| 并发 | lockdep_assert | 4,799 | 1,890 | 2.54 | 1.89 |
| 并发 | might_sleep | 626 | 540 | 1.16 | 0.86 |
| 并发 | per_cpu_defs | 966 | 823 | 1.17 | 0.87 |
| 声明式表 | ctl_tables | 205 | 188 | 1.09 | 0.81 |
| 声明式表 | module_params | 7,045 | 6,806 | 1.04 | 0.77 |
| 声明式表 | device_attrs | 4,705 | 4,028 | 1.17 | 0.87 |
| 声明式表 | attribute_groups | 610 | 331 | 1.84 | 1.37 |
| 声明式表 | sysfs_emit | 5,466 | 457 | 11.96 | 8.89 |
| 声明式表 | nla_policies | 755 | 469 | 1.61 | 1.20 |
| 声明式表 | fs_parameter_specs | 79 | 33 | 2.39 | 1.78 |
| 声明式表 | cftypes | 47 | 34 | 1.38 | 1.03 |
| 声明式表 | seq_ops | 359 | 332 | 1.08 | 0.80 |
| 声明式表 | show_attrs | 758 | 463 | 1.64 | 1.22 |
| 声明式表 | pci_fixups | 1,070 | 925 | 1.16 | 0.86 |
| 声明式表 | dmi_tables | 309 | 215 | 1.44 | 1.07 |
| 声明式表 | unusual_devs | 391 | 374 | 1.05 | 0.78 |
| 声明式表 | setup_params | 767 | 706 | 1.09 | 0.81 |
| 声明式表 | syscall_defines | 634 | 603 | 1.05 | 0.78 |
| 声明式表 | compat_syscall_defines | 148 | 166 | 0.89 | 0.66 |
| 声明式表 | is_enabled | 9,225 | 5,779 | 1.60 | 1.19 |
| 声明式表 | ifdef_config_in_c | 29,734 | 28,378 | 1.05 | 0.78 |
| 声明式表 | ifdef_config_in_h | 13,618 | 11,517 | 1.18 | 0.88 |
| 声明式表 | kconfig_symbols | 22,123 | 19,069 | 1.16 | 0.86 |
| 声明式表 | kbuild_obj_rules | 17,750 | 15,287 | 1.16 | 0.86 |
| 声明式表 | ynl_specs | 30 | 0 | 新 | 新 |
| 声明式表 | generated_file_markers | 899 | 549 | 1.64 | 1.22 |
| 状态机与事务 | state_enums | 1,521 | 1,203 | 1.26 | 0.94 |
| 状态机与事务 | set_state_fns | 341 | 291 | 1.17 | 0.87 |
| 状态机与事务 | commit_fns | 1,162 | 952 | 1.22 | 0.91 |
| 状态机与事务 | abort_fns | 2,089 | 1,606 | 1.30 | 0.97 |
| 状态机与事务 | atomic_check_slots | 307 | 197 | 1.56 | 1.16 |
| 流控与资源 | netif_stop_wake | 2,323 | 2,366 | 0.98 | 0.73 |
| 流控与资源 | napi_add | 338 | 242 | 1.40 | 1.04 |
| 流控与资源 | mempool | 187 | 164 | 1.14 | 0.85 |
| 流控与资源 | shrinker | 46 | 37 | 1.24 | 0.92 |
| 流控与资源 | percpu_counter | 542 | 388 | 1.40 | 1.04 |
| 流控与资源 | ratelimited | 3,346 | 2,195 | 1.52 | 1.13 |
| 流控与资源 | blk_tag_sets | 33 | 39 | 0.85 | 0.63 |
| 安全惯用法 | uaccess | 8,944 | 8,802 | 1.02 | 0.76 |
| 安全惯用法 | copy_struct_from_user | 48 | 20 | 2.40 | 1.78 |
| 安全惯用法 | user_annotation | 15,287 | 13,775 | 1.11 | 0.82 |
| 安全惯用法 | build_asserts | 5,934 | 3,270 | 1.81 | 1.35 |
| 安全惯用法 | warn_on | 20,898 | 14,610 | 1.43 | 1.06 |
| 安全惯用法 | bug_on | 8,692 | 10,291 | 0.84 | 0.63 |
| 安全惯用法 | overflow_helpers | 1,706 | 986 | 1.73 | 1.29 |
| 安全惯用法 | typed_alloc | 17,748 | 0 | 新 | 新 |
| 安全惯用法 | sizeof_alloc | 730 | 12,018 | 0.06 | 0.05 |
| 安全惯用法 | strscpy | 4,670 | 1,106 | 4.22 | 3.14 |
| 安全惯用法 | legacy_strcpy | 1,131 | 4,511 | 0.25 | 0.19 |
| 安全惯用法 | must_check | 1,477 | 881 | 1.68 | 1.25 |
| 安全惯用法 | counted_by | 486 | 0 | 新 | 新 |
| 安全惯用法 | fallthrough | 4,895 | 4,046 | 1.21 | 0.90 |
| 安全惯用法 | poll_timeout | 2,547 | 934 | 2.73 | 2.03 |
| 安全惯用法 | field_get_prep | 23,915 | 4,774 | 5.01 | 3.72 |
| 安全惯用法 | genmask | 36,103 | 12,396 | 2.91 | 2.16 |
| 测试与工具 | kunit_cases | 2,446 | 183 | 13.37 | 9.93 |
| 测试与工具 | kunit_suites | 271 | 22 | 12.32 | 9.15 |
| 测试与工具 | kselftest_harness_tests | 1,391 | 274 | 5.08 | 3.77 |
| 测试与工具 | cocci_rules | 76 | 72 | 1.06 | 0.78 |
| 测试与工具 | checkpatch_message_types | 224 | 205 | 1.09 | 0.81 |
| 测试与工具 | kerneldoc_blocks | 82,896 | 64,647 | 1.28 | 0.95 |
| BPF | kfunc_flags | 380 | 0 | 新 | 新 |
| BPF | bpf_helpers | 279 | 204 | 1.37 | 1.02 |
| BPF | struct_ops_reg | 15 | 0 | 新 | 新 |
| Rust | rs_files | 345 | 0 | 新 | 新 |
| Rust | rs_lines | 137,550 | 0 | 新 | 新 |
| Rust | rs_vtable | 49 | 0 | 新 | 新 |
| Rust | rs_safety_comments | 2,187 | 0 | 新 | 新 |
| Rust | rs_unsafe | 2,854 | 0 | 新 | 新 |
| Rust | rs_driver_macros | 38 | 0 | 新 | 新 |
| Rust | rs_pin_init | 130 | 0 | 新 | 新 |

## 3. 排行（排除了文件个数、去重符号数等非行数口径的项；5.11.4 为 0 的项在增长列记为「新」）

### 7.0 里最普及的 20 个模式（按 7.0 计数）

| 名字 | 7.0 | 5.11.4 | 增长 | 归一化 |
|---|---:|---:|---:|---:|
| goto_stmts | 204,417 | 173,206 | 1.18 | 0.88 |
| kerneldoc_blocks | 82,896 | 64,647 | 1.28 | 0.95 |
| spin_lock | 38,737 | 38,860 | 1.00 | 0.74 |
| export_symbol | 38,639 | 32,383 | 1.19 | 0.89 |
| devm_calls | 36,569 | 23,467 | 1.56 | 1.16 |
| is_err | 36,181 | 26,271 | 1.38 | 1.02 |
| genmask | 36,103 | 12,396 | 2.91 | 2.16 |
| ifdef_config_in_c | 29,734 | 28,378 | 1.05 | 0.78 |
| mutex_lock | 24,157 | 21,626 | 1.12 | 0.83 |
| field_get_prep | 23,915 | 4,774 | 5.01 | 3.72 |
| container_of | 22,397 | 17,325 | 1.29 | 0.96 |
| kconfig_symbols | 22,123 | 19,069 | 1.16 | 0.86 |
| warn_on | 20,898 | 14,610 | 1.43 | 1.06 |
| ops_instances_const | 20,169 | 15,066 | 1.34 | 0.99 |
| kbuild_obj_rules | 17,750 | 15,287 | 1.16 | 0.86 |
| typed_alloc | 17,748 | 0 | 新 | 新 |
| err_ptr | 16,233 | 11,143 | 1.46 | 1.08 |
| user_annotation | 15,287 | 13,775 | 1.11 | 0.82 |
| ifdef_config_in_h | 13,618 | 11,517 | 1.18 | 0.88 |
| module_device_table | 9,698 | 6,831 | 1.42 | 1.06 |

### 归一化增长最快的 20 个模式（要求 5.11.4 计数 >= 20，以免小基数噪声）

| 名字 | 7.0 | 5.11.4 | 增长 | 归一化 |
|---|---:|---:|---:|---:|
| export_symbol_ns | 1,990 | 63 | 31.59 | 23.47 |
| dev_err_probe | 7,987 | 277 | 28.83 | 21.43 |
| kunit_cases | 2,446 | 183 | 13.37 | 9.93 |
| kunit_suites | 271 | 22 | 12.32 | 9.15 |
| sysfs_emit | 5,466 | 457 | 11.96 | 8.89 |
| kselftest_harness_tests | 1,391 | 274 | 5.08 | 3.77 |
| field_get_prep | 23,915 | 4,774 | 5.01 | 3.72 |
| strscpy | 4,670 | 1,106 | 4.22 | 3.14 |
| static_call | 134 | 34 | 3.94 | 2.93 |
| genmask | 36,103 | 12,396 | 2.91 | 2.16 |
| poll_timeout | 2,547 | 934 | 2.73 | 2.03 |
| lockdep_assert | 4,799 | 1,890 | 2.54 | 1.89 |
| copy_struct_from_user | 48 | 20 | 2.40 | 1.78 |
| fs_parameter_specs | 79 | 33 | 2.39 | 1.78 |
| static_keys | 327 | 154 | 2.12 | 1.58 |
| static_branch | 707 | 371 | 1.91 | 1.42 |
| weak_defaults | 962 | 514 | 1.87 | 1.39 |
| attribute_groups | 610 | 331 | 1.84 | 1.37 |
| build_asserts | 5,934 | 3,270 | 1.81 | 1.35 |
| overflow_helpers | 1,706 | 986 | 1.73 | 1.29 |

### 在萎缩的模式（归一化增长 < 1，按增长升序）

| 名字 | 7.0 | 5.11.4 | 增长 | 归一化 |
|---|---:|---:|---:|---:|
| sizeof_alloc | 730 | 12,018 | 0.06 | 0.05 |
| legacy_strcpy | 1,131 | 4,511 | 0.25 | 0.19 |
| tasklet_legacy | 249 | 347 | 0.72 | 0.53 |
| bug_on | 8,692 | 10,291 | 0.84 | 0.63 |
| blk_tag_sets | 33 | 39 | 0.85 | 0.63 |
| compat_syscall_defines | 148 | 166 | 0.89 | 0.66 |
| ops_instances_nonconst | 1,568 | 1,729 | 0.91 | 0.67 |
| timer_setup | 984 | 1,060 | 0.93 | 0.69 |
| nf_hooks | 87 | 90 | 0.97 | 0.72 |
| module_init | 3,070 | 3,128 | 0.98 | 0.73 |
| netif_stop_wake | 2,323 | 2,366 | 0.98 | 0.73 |
| timer_sync_del | 1,169 | 1,187 | 0.98 | 0.73 |
| eprobe_defer | 1,802 | 1,809 | 1.00 | 0.74 |
| spin_lock | 38,737 | 38,860 | 1.00 | 0.74 |
| uaccess | 8,944 | 8,802 | 1.02 | 0.76 |
| module_params | 7,045 | 6,806 | 1.04 | 0.77 |
| pci_id_tables | 1,013 | 973 | 1.04 | 0.77 |
| unusual_devs | 391 | 374 | 1.05 | 0.78 |
| initcalls | 2,420 | 2,310 | 1.05 | 0.78 |
| ifdef_config_in_c | 29,734 | 28,378 | 1.05 | 0.78 |
| syscall_defines | 634 | 603 | 1.05 | 0.78 |
| plain_irq | 3,076 | 2,861 | 1.08 | 0.80 |
| wake_up | 3,739 | 3,467 | 1.08 | 0.80 |
| seq_ops | 359 | 332 | 1.08 | 0.80 |
| notifier_blocks | 580 | 536 | 1.08 | 0.80 |
| setup_params | 767 | 706 | 1.09 | 0.81 |
| usb_id_tables | 426 | 391 | 1.09 | 0.81 |
| ctl_tables | 205 | 188 | 1.09 | 0.81 |
| wait_event | 1,875 | 1,710 | 1.10 | 0.81 |
| user_annotation | 15,287 | 13,775 | 1.11 | 0.82 |
| mutex_lock | 24,157 | 21,626 | 1.12 | 0.83 |
| seq_retry | 371 | 330 | 1.12 | 0.84 |
| mempool | 187 | 164 | 1.14 | 0.85 |
| security_call_sites | 784 | 680 | 1.15 | 0.86 |
| kref_ops | 1,946 | 1,684 | 1.16 | 0.86 |
| pci_fixups | 1,070 | 925 | 1.16 | 0.86 |
| might_sleep | 626 | 540 | 1.16 | 0.86 |
| kconfig_symbols | 22,123 | 19,069 | 1.16 | 0.86 |
| kbuild_obj_rules | 17,750 | 15,287 | 1.16 | 0.86 |
| lsm_hook_defs | 273 | 234 | 1.17 | 0.87 |
| device_attrs | 4,705 | 4,028 | 1.17 | 0.87 |
| set_state_fns | 341 | 291 | 1.17 | 0.87 |
| per_cpu_defs | 966 | 823 | 1.17 | 0.87 |
| kthread | 470 | 400 | 1.18 | 0.87 |
| goto_stmts | 204,417 | 173,206 | 1.18 | 0.88 |
| ifdef_config_in_h | 13,618 | 11,517 | 1.18 | 0.88 |
| export_symbol | 38,639 | 32,383 | 1.19 | 0.89 |
| notifier_register | 1,164 | 971 | 1.20 | 0.89 |
| fallthrough | 4,895 | 4,046 | 1.21 | 0.90 |
| completion | 6,929 | 5,712 | 1.21 | 0.90 |
| commit_fns | 1,162 | 952 | 1.22 | 0.91 |
| work_queue | 5,990 | 4,841 | 1.24 | 0.92 |
| shrinker | 46 | 37 | 1.24 | 0.92 |
| ops_type_defs | 1,664 | 1,329 | 1.25 | 0.93 |
| work_init | 3,787 | 3,013 | 1.26 | 0.93 |
| state_enums | 1,521 | 1,203 | 1.26 | 0.94 |
| rcu_dereference | 3,757 | 2,938 | 1.28 | 0.95 |
| rcu_read_lock | 4,844 | 3,783 | 1.28 | 0.95 |
| kerneldoc_blocks | 82,896 | 64,647 | 1.28 | 0.95 |
| container_of | 22,397 | 17,325 | 1.29 | 0.96 |
| abort_fns | 2,089 | 1,606 | 1.30 | 0.97 |
| work_cancel_sync | 2,725 | 2,057 | 1.32 | 0.98 |
| ops_instances_const | 20,169 | 15,066 | 1.34 | 0.99 |

## 4. 5.11.4 为 0、7.0 大于 0 的模式

| 名字 | 7.0 |
|---|---:|
| guard | 5,518 |
| scoped_guard | 1,809 |
| free_attr | 1,338 |
| define_cleanup_classes | 259 |
| ynl_specs | 30 |
| typed_alloc | 17,748 |
| counted_by | 486 |
| kfunc_flags | 380 |
| struct_ops_reg | 15 |
| rs_files | 345 |
| rs_lines | 137,550 |
| rs_vtable | 49 |
| rs_safety_comments | 2,187 |
| rs_unsafe | 2,854 |
| rs_driver_macros | 38 |
| rs_pin_init | 130 |

## 5. 方法说明

- 脚本：统计脚本是一次性的，没有放进仓库。每个模式的正则和文件范围记在 `survey/z19-stats.csv` 的 `regex`、`scope` 两列，按下面的口径可以重跑。
- 工具：ripgrep 14.1.1（经 Claude Code 内置二进制调用），`rg -c -H --no-ignore --hidden` 按文件取匹配行数后求和。口径是匹配行数，不是匹配次数：同一行出现两次只算一次。
- 目录拆分按相对路径第一段；`include/` 指顶层 include，`arch/*/include` 归入 arch；`tools/`、`samples/`、`Documentation/`、`scripts/`、`rust/`、`io_uring/` 等归 other。注意 `tools/` 和 `scripts/` 里的 .c/.h 也被计入总数与基线。
- 全树（含 tools、samples）统计，没有排除 `Documentation/` 里的 .c/.h 示例。
- 误差来源：纯正则，不理解注释、字符串、`#if 0` 块和宏展开；`complete(`、`BUG()` 等词容易误匹配；`wake_up\w*(` 和 `wait_event\w*(` 包含宏定义与文档行；7.0 新增了大量由宏生成的代码，直接统计会低估对应形状。
- 5.11.4 的 `ifdef_config_*`、`kconfig_symbols`、`kbuild_obj_rules` 与 7.0 同口径。
- `kselftest_harness_tests` 只算 `tools/testing/selftests/`；`lsm_hook_defs` 只算 `include/linux/lsm_hook_defs.h`。
- 抽样：每个模式在 7.0 里随机（seed=1）取 3 个命中文件各看第一处命中，原始抽样结果没有保留在仓库里；人工复核结论写入 CSV 的 sample_ok / notes 列。

### 被修正过的正则
- 无，全部使用任务给定的正则。
