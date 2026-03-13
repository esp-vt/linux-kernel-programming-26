# Part 6: AI Usage Reflection

## AI Tools Used

I used Claude (Anthropic).

- **Part 2 (Kernel Module)**: Used Claude to help debug a `struct module` size mismatch and a vermagic mismatch after rebooting to a different kernel, to identify that `SCHED_LOAD_SHIFT` is not exported to modules (requiring the hardcoded `>> 10` shift), and to design the Stage 3–5 kprobe handler logic for EEVDF metrics and per-CPU statistics.
- **Part 3 (Experiments)**: Used Claude to write the shell scripts (`run_fairness.sh`, `run_sleeper.sh`, `run_slice_scaling.sh`) and to help analyze and write up the experimental results in `experiments.md`.
- **Part 4 (Policies)**: Used Claude to interpret the `policies.md` data tables and write the analysis answering each question.
- **Part 5 (sched_ext)**: Used Claude to implement the `lkp_sched_wrr.bpf.c` BPF program and `lkp_sched_wrr.c` user-space loader, debug the BPF verifier error (`bpf_map_lookup_elem` with a `trusted_ptr` key), run the comparison experiments, and write the `evaluation-report.md`.

## Helpful Example

When implementing Stage 3 of the kernel module, I needed to distinguish voluntary from involuntary context switches using the kprobe `pick_next_task_fair` hook. Claude correctly identified that `prev->__state == TASK_RUNNING` means the task was preempted (involuntary), while any other state means it blocked voluntarily. It also pointed out that `se.deadline` and `se.vlag` are the correct EEVDF-specific fields and explained the relationship between `vlag` and the lag concept from the EEVDF paper. This saved significant time compared to reading the kernel source manually.

## Unhelpful Example

When debugging the BPF verifier error in `lkp_sched_wrr.bpf.c`, Claude initially suggested passing `&p->pid` directly to `bpf_map_lookup_elem`, which is exactly what caused the error. The verifier rejects trusted pointers to `task_struct` fields as map key arguments because it cannot guarantee the pointer is safe to write through. The fix (copying `p->pid` to a local stack variable first) was simple once I read the verifier error message carefully, but Claude's first suggestion was incorrect.

## What You Learned

By running the experiments myself and observing the actual kernel behavior, I learned that EEVDF's lag-tracking is far more impactful for interactive workloads than I expected. The experiment in Part 3 Task 3.2 showed that a sleeper gets only 5 involuntary context switches in 20 seconds while a CPU hog has 3244 — and yet both tasks maintain nearly identical virtual runtimes. If I had only read the EEVDF paper or relied on AI-generated explanations, I would not have developed an intuitive sense for how quickly the scheduler reacts to wakeup events (within one pipe round-trip latency of ~13 µs).
