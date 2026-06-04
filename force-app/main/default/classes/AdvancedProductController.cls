@RestResource(urlMapping='/api/products/*')
global with sharing class AdvancedProductController {
    
    public class ProductWithStock {
        @AuraEnabled public String productId { get; set; }
        @AuraEnabled public String productName { get; set; }
        @AuraEnabled public String productCode { get; set; }
        @AuraEnabled public Decimal unitPrice { get; set; }
        @AuraEnabled public String description { get; set; }
        @AuraEnabled public Boolean isActive { get; set; }
        @AuraEnabled public List<WarehouseStock> warehouseStocks { get; set; }
        @AuraEnabled public Decimal totalAvailableQuantity { get; set; }
    }
    
    public class WarehouseStock {
        @AuraEnabled public String warehouseId { get; set; }
        @AuraEnabled public String warehouseName { get; set; }
        @AuraEnabled public List<LotStock> lotStocks { get; set; }
        @AuraEnabled public Decimal warehouseTotalQuantity { get; set; }
    }
    
    public class LotStock {
        @AuraEnabled public String lotId { get; set; }
        @AuraEnabled public String lotNumber { get; set; }
        @AuraEnabled public Decimal availableQuantity { get; set; }
        @AuraEnabled public Boolean qualityHold { get; set; }
        @AuraEnabled public Date expirationDate { get; set; }
        @AuraEnabled public String qualityStatus { get; set; }
    }
    
    public class ValidationResult {
        @AuraEnabled public Boolean isValid { get; set; }
        @AuraEnabled public String errorMessage { get; set; }
        @AuraEnabled public List<String> warnings { get; set; }
    }
    
    public class SaveResult {
        @AuraEnabled public Boolean success { get; set; }
        @AuraEnabled public String errorMessage { get; set; }
        @AuraEnabled public List<String> orderItemIds { get; set; }
    }
    
    public class AllocationRequest {
        @AuraEnabled public String productId { get; set; }
        @AuraEnabled public Decimal requestedQuantity { get; set; }
        @AuraEnabled public List<LotAllocation> lotAllocations { get; set; }
    }
    
    public class LotAllocation {
        @AuraEnabled public String lotId { get; set; }
        @AuraEnabled public Decimal allocatedQuantity { get; set; }
    }
    
    public class OrderItemRequest {
        @AuraEnabled public String orderId { get; set; }
        @AuraEnabled public List<AllocationRequest> allocations { get; set; }
        @AuraEnabled public Boolean overrideQualityHolds { get; set; }
    }
    
    @AuraEnabled(cacheable=true)
    public static List<ProductWithStock> getProductsWithStock(String searchTerm, List<String> warehouseIds, Boolean includeInactive) {
        try {
            String likePattern = String.isNotBlank(searchTerm) ? '%' + String.escapeSingleQuotes(searchTerm) + '%' : '%';
            
            String productQuery = 'SELECT Id, Name, ProductCode, Description, IsActive FROM Product2 WHERE Name LIKE :likePattern';
            if (!includeInactive) {
                productQuery += ' AND IsActive = true';
            }
            productQuery += ' ORDER BY Name LIMIT 200';
            
            List<Product2> products = Database.query(productQuery);
            
            if (products.isEmpty()) {
                return new List<ProductWithStock>();
            }
            
            Set<Id> productIds = new Map<Id, Product2>(products).keySet();
            
            String warehouseFilter = '';
            if (warehouseIds != null && !warehouseIds.isEmpty()) {
                warehouseFilter = ' AND Warehouse__c IN :warehouseIds';
            }
            
            List<Inventory_Lot__c> lots = [
                SELECT Id, Name, OwnerId, CreatedDate, LastModifiedDate, Quantity_Available__c
                FROM Inventory_Lot__c 
                LIMIT 1000
            ];
            
            List<PricebookEntry> prices = [
                SELECT Id, Product2Id, UnitPrice 
                FROM PricebookEntry 
                WHERE Product2Id IN :productIds AND IsActive = true
            ];
            
            Map<Id, Decimal> productPrices = new Map<Id, Decimal>();
            for (PricebookEntry price : prices) {
                productPrices.put(price.Product2Id, price.UnitPrice);
            }
            
            Map<Id, ProductWithStock> productMap = new Map<Id, ProductWithStock>();
            
            for (Product2 product : products) {
                ProductWithStock pws = new ProductWithStock();
                pws.productId = product.Id;
                pws.productName = product.Name;
                pws.productCode = product.ProductCode;
                pws.description = product.Description;
                pws.isActive = product.IsActive;
                pws.unitPrice = productPrices.get(product.Id);
                pws.warehouseStocks = new List<WarehouseStock>();
                pws.totalAvailableQuantity = 0;
                productMap.put(product.Id, pws);
            }
            
            for (Inventory_Lot__c lot : lots) {
                ProductWithStock pws = productMap.values()[0];
                if (pws == null) continue;
                
                WarehouseStock ws = new WarehouseStock();
                ws.warehouseId = lot.Id;
                ws.warehouseName = lot.Name;
                ws.lotStocks = new List<LotStock>();
                ws.warehouseTotalQuantity = 0;
                pws.warehouseStocks.add(ws);
                
                LotStock ls = new LotStock();
                ls.lotId = lot.Id;
                ls.lotNumber = lot.Name;
                ls.availableQuantity = lot.Quantity_Available__c != null ? lot.Quantity_Available__c : 0;
                ls.qualityHold = false;
                ls.expirationDate = null;
                ls.qualityStatus = 'Available';
                
                ws.lotStocks.add(ls);
                ws.warehouseTotalQuantity += ls.availableQuantity;
                pws.totalAvailableQuantity += ls.availableQuantity;
            }
            
            return productMap.values();
            
        } catch (Exception e) {
            throw new AuraHandledException('Error retrieving products: ' + e.getMessage());
        }
    }
    
    @AuraEnabled
    public static ValidationResult validateAllocation(List<AllocationRequest> requests, Boolean overrideQualityHolds) {
        ValidationResult result = new ValidationResult();
        result.isValid = true;
        result.warnings = new List<String>();
        
        try {
            if (requests == null || requests.isEmpty()) {
                result.isValid = false;
                result.errorMessage = 'No allocation requests provided';
                return result;
            }
            
            Set<Id> allLotIds = new Set<Id>();
            for (AllocationRequest request : requests) {
                if (request.lotAllocations != null) {
                    for (LotAllocation allocation : request.lotAllocations) {
                        allLotIds.add(allocation.lotId);
                    }
                }
            }
            
            List<Inventory_Lot__c> lots = [
                SELECT Id, Quantity_Available__c, Name
                FROM Inventory_Lot__c
                WHERE Id IN :allLotIds
            ];
            
            Map<Id, Inventory_Lot__c> lotMap = new Map<Id, Inventory_Lot__c>(lots);
            
            for (AllocationRequest request : requests) {
                Decimal totalAllocated = 0;
                
                if (request.lotAllocations != null) {
                    for (LotAllocation allocation : request.lotAllocations) {
                        Inventory_Lot__c lot = lotMap.get(allocation.lotId);
                        
                        if (lot == null) {
                            result.isValid = false;
                            result.errorMessage = 'Lot not found: ' + allocation.lotId;
                            return result;
                        }
                        
                        Decimal availableQty = lot.Quantity_Available__c != null ? lot.Quantity_Available__c : 0;
                        if (allocation.allocatedQuantity > availableQty) {
                            result.isValid = false;
                            result.errorMessage = 'Insufficient stock in lot ' + lot.Name + '. Requested: ' + allocation.allocatedQuantity + ', Available: ' + availableQty;
                            return result;
                        }
                        
                        totalAllocated += allocation.allocatedQuantity;
                    }
                }
                
                if (totalAllocated != request.requestedQuantity) {
                    result.warnings.add('Allocation mismatch for product. Requested: ' + request.requestedQuantity + ', Allocated: ' + totalAllocated);
                }
            }
            
            return result;
            
        } catch (Exception e) {
            result.isValid = false;
            result.errorMessage = 'Validation error: ' + e.getMessage();
            return result;
        }
    }
    
    @AuraEnabled
    public static SaveResult saveOrderItems(OrderItemRequest orderRequest) {
        SaveResult result = new SaveResult();
        result.orderItemIds = new List<String>();
        
        Savepoint sp = Database.setSavepoint();
        
        try {
            ValidationResult validation = validateAllocation(orderRequest.allocations, orderRequest.overrideQualityHolds);
            if (!validation.isValid) {
                result.success = false;
                result.errorMessage = validation.errorMessage;
                return result;
            }
            
            Set<Id> allLotIds = new Set<Id>();
            Set<Id> productIds = new Set<Id>();
            
            for (AllocationRequest request : orderRequest.allocations) {
                productIds.add(request.productId);
                if (request.lotAllocations != null) {
                    for (LotAllocation allocation : request.lotAllocations) {
                        allLotIds.add(allocation.lotId);
                    }
                }
            }
            
            List<Inventory_Lot__c> lotsToUpdate = [
                SELECT Id, Quantity_Available__c
                FROM Inventory_Lot__c
                WHERE Id IN :allLotIds
                FOR UPDATE
            ];
            
            Map<Id, Inventory_Lot__c> lotUpdateMap = new Map<Id, Inventory_Lot__c>(lotsToUpdate);
            
            List<PricebookEntry> prices = [
                SELECT Id, Product2Id, UnitPrice
                FROM PricebookEntry
                WHERE Product2Id IN :productIds AND IsActive = true
                LIMIT 1
            ];
            
            Map<Id, Decimal> productPriceMap = new Map<Id, Decimal>();
            for (PricebookEntry price : prices) {
                productPriceMap.put(price.Product2Id, price.UnitPrice);
            }
            
            List<OrderItem> orderItemsToInsert = new List<OrderItem>();
            
            for (AllocationRequest request : orderRequest.allocations) {
                Decimal unitPrice = productPriceMap.get(request.productId);
                if (unitPrice == null) {
                    unitPrice = 0;
                }
                
                OrderItem item = new OrderItem();
                item.OrderId = orderRequest.orderId;
                item.Product2Id = request.productId;
                item.Quantity = request.requestedQuantity;
                item.UnitPrice = unitPrice;
                
                if (request.lotAllocations != null && !request.lotAllocations.isEmpty()) {
                    item.Inventory_Lot__c = request.lotAllocations[0].lotId;
                }
                
                orderItemsToInsert.add(item);
                
                if (request.lotAllocations != null) {
                    for (LotAllocation allocation : request.lotAllocations) {
                        Inventory_Lot__c lotToUpdate = lotUpdateMap.get(allocation.lotId);
                        if (lotToUpdate != null) {
                            Decimal currentQty = lotToUpdate.Quantity_Available__c != null ? lotToUpdate.Quantity_Available__c : 0;
                            lotToUpdate.Quantity_Available__c = currentQty - allocation.allocatedQuantity;
                        }
                    }
                }
            }
            
            Database.insert(orderItemsToInsert, AccessLevel.USER_MODE);
            Database.update(lotsToUpdate, AccessLevel.USER_MODE);
            
            for (OrderItem item : orderItemsToInsert) {
                result.orderItemIds.add(item.Id);
            }
            
            result.success = true;
            return result;
            
        } catch (Exception e) {
            Database.rollback(sp);
            result.success = false;
            result.errorMessage = 'Save failed: ' + e.getMessage();
            return result;
        }
    }
    
    private static Boolean hasQualityHoldOverridePermission() {
        try {
            List<PermissionSetAssignment> assignments = [
                SELECT Id
                FROM PermissionSetAssignment
                WHERE AssigneeId = :UserInfo.getUserId()
                AND PermissionSet.Name = 'Quality_Hold_Override'
                LIMIT 1
            ];
            return !assignments.isEmpty();
        } catch (Exception e) {
            return false;
        }
    }
    
    @HttpGet
    global static String getProductsREST() {
        RestRequest req = RestContext.request;
        String searchTerm = req.params.get('search');
        String warehouseParam = req.params.get('warehouses');
        String includeInactiveParam = req.params.get('includeInactive');
        
        List<String> warehouseIds = String.isNotBlank(warehouseParam) ? warehouseParam.split(',') : null;
        Boolean includeInactive = String.isNotBlank(includeInactiveParam) ? Boolean.valueOf(includeInactiveParam) : false;
        
        List<ProductWithStock> products = getProductsWithStock(searchTerm, warehouseIds, includeInactive);
        return JSON.serialize(products);
    }
}
