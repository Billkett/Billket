-- Additive (release 1.0.21): indexes only, found missing in the 2026-12-07 load test.
-- No data is changed. CONCURRENTLY: the live server keeps working while they build.
-- Run each statement on its own (not inside a transaction). Safe to run again.
CREATE INDEX CONCURRENTLY IF NOT EXISTS "InvoiceItem_invoiceId_idx" ON "InvoiceItem"("invoiceId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "InvoiceItem_productId_idx" ON "InvoiceItem"("productId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "QuotationItem_quotationId_idx" ON "QuotationItem"("quotationId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "SalesOrderItem_orderId_idx" ON "SalesOrderItem"("orderId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "PurchaseOrderItem_orderId_idx" ON "PurchaseOrderItem"("orderId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "DeliveryChallanItem_challanId_idx" ON "DeliveryChallanItem"("challanId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "ReturnItem_returnId_idx" ON "ReturnItem"("returnId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "Invoice_businessId_createdAt_idx" ON "Invoice"("businessId", "createdAt");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "Invoice_customerId_idx" ON "Invoice"("customerId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "Expense_businessId_createdAt_idx" ON "Expense"("businessId", "createdAt");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "SyncQueueItem_businessId_createdAt_id_idx" ON "SyncQueueItem"("businessId", "createdAt", "id");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "StockMove_productId_idx" ON "StockMove"("productId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "LedgerEntry_businessId_idx" ON "LedgerEntry"("businessId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "LedgerEntry_invoiceId_idx" ON "LedgerEntry"("invoiceId");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "AuditLog_businessId_createdAt_idx" ON "AuditLog"("businessId", "createdAt");
CREATE INDEX CONCURRENTLY IF NOT EXISTS "SubscriptionOrder_businessId_status_idx" ON "SubscriptionOrder"("businessId", "status");
