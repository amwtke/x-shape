package com.acme.report;

import java.util.concurrent.ExecutorService;

import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RestController;

@RestController
public class ExportController {

    private final ExportLimiter limiter;
    private final ExportTicketRepository tickets;
    private final ExportService exportService;
    private final ExecutorService exportExecutor;

    public ExportController(ExportLimiter limiter, ExportTicketRepository tickets,
                            ExportService exportService, ExecutorService exportExecutor) {
        this.limiter = limiter;
        this.tickets = tickets;
        this.exportService = exportService;
        this.exportExecutor = exportExecutor;
    }

    @PostMapping("/exports")
    public ExportTicket start(@RequestBody ExportRequest req,
                              @AuthenticationPrincipal TenantUser user) throws InterruptedException {
        String tenantId = user.tenantId();
        while (!limiter.tryEnter(tenantId)) {
            Thread.sleep(500);
        }
        ExportTicket ticket = tickets.create(tenantId, req);
        exportExecutor.submit(() -> exportService.run(ticket));
        limiter.leave(tenantId);
        return ticket;
    }
}
