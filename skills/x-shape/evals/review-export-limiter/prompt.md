---
tags: [skill-creator]
max_turns: 40
timeout_seconds: 1200
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash]
---

Can you review this before I merge? We need to cap report exports at 5 running per tenant. Product says extra requests should wait a bit and then get a "system busy" response. We run three instances behind a load balancer.

Input files: ExportLimiter.java, ExportController.java
