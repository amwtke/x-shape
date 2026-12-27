package com.acme.report;

import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.stereotype.Component;

@Component
public class ExportLimiter {

    private static final int MAX_PER_TENANT = 5;

    private final StringRedisTemplate redis;

    public ExportLimiter(StringRedisTemplate redis) {
        this.redis = redis;
    }

    public boolean tryEnter(String tenantId) {
        String key = "export:running:" + tenantId;
        String cur = redis.opsForValue().get(key);
        int running = cur == null ? 0 : Integer.parseInt(cur);
        if (running <= MAX_PER_TENANT) {
            redis.opsForValue().increment(key);
            return true;
        }
        return false;
    }

    public void leave(String tenantId) {
        redis.opsForValue().decrement("export:running:" + tenantId);
    }
}
