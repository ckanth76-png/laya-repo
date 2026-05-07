public with sharing class DiscountApprovalHandler {
    
    public class DiscountApprovalResult {
        @InvocableVariable public String opportunityId;
        @InvocableVariable public Decimal riskScore;
        @InvocableVariable public String approverId;
        @InvocableVariable public String riskLevel;
        @InvocableVariable public String errorMessage;
    }
    
    public class DiscountApprovalInput {
        @InvocableVariable(required=true) public List<String> opportunityIds;
    }
    
    @InvocableMethod(label='Calculate Discount Risk Scores' description='Calculates risk scores and determines required approvers for opportunity discounts')
    public static List<DiscountApprovalResult> calculateDiscountRisk(List<DiscountApprovalInput> inputs) {
        List<DiscountApprovalResult> results = new List<DiscountApprovalResult>();
        
        try {
            if (inputs == null || inputs.isEmpty() || inputs[0].opportunityIds == null) {
                return results;
            }
            
            Set<Id> oppIds = new Set<Id>();
            for (String oppId : inputs[0].opportunityIds) {
                if (String.isNotBlank(oppId)) {
                    oppIds.add(Id.valueOf(oppId));
                }
            }
            
            if (oppIds.isEmpty()) {
                return results;
            }
            
            // Bulk query opportunities with account data
            Map<Id, Opportunity> oppMap = new Map<Id, Opportunity>([
                SELECT Id, Name, Amount, Discount_Percentage__c, StageName, CloseDate,
                       Account.Id, Account.Name, Account.Region__c, Account.Annual_Revenue__c,
                       Account.Credit_Rating__c, OwnerId, CurrencyIsoCode
                FROM Opportunity 
                WHERE Id IN :oppIds
            ]);
            
            // Get historical performance data for accounts
            Map<Id, AggregateResult> accountHistoryMap = new Map<Id, AggregateResult>();
            for (AggregateResult ar : [
                SELECT AccountId, AVG(Discount_Percentage__c) avgDiscount, 
                       COUNT(Id) totalOpps, SUM(Amount) totalRevenue
                FROM Opportunity 
                WHERE AccountId IN (SELECT AccountId FROM Opportunity WHERE Id IN :oppIds)
                  AND IsWon = true AND CloseDate = LAST_N_YEARS:2
                GROUP BY AccountId
            ]) {
                accountHistoryMap.put((Id)ar.get('AccountId'), ar);
            }
            
            // Get regional approvers
            Map<String, Id> regionApproverMap = getRegionalApprovers();
            
            // Process each opportunity
            for (Id oppId : oppIds) {
                DiscountApprovalResult result = new DiscountApprovalResult();
                result.opportunityId = String.valueOf(oppId);
                
                try {
                    Opportunity opp = oppMap.get(oppId);
                    if (opp == null) {
                        result.errorMessage = 'Opportunity not found';
                        results.add(result);
                        continue;
                    }
                    
                    // Calculate risk score
                    Decimal riskScore = calculateRiskScore(opp, accountHistoryMap.get(opp.Account.Id));
                    result.riskScore = riskScore;
                    
                    // Determine risk level and approver
                    String region = opp.Account.Region__c;
                    Decimal discountThreshold = getRegionalThreshold(region);
                    
                    if (opp.Discount_Percentage__c > discountThreshold || riskScore > 70) {
                        result.riskLevel = 'High';
                        result.approverId = regionApproverMap.get(region);
                    } else if (riskScore > 40) {
                        result.riskLevel = 'Medium';
                        result.approverId = regionApproverMap.get(region);
                    } else {
                        result.riskLevel = 'Low';
                        result.approverId = opp.OwnerId; // Auto-approve
                    }
                    
                } catch (Exception e) {
                    result.errorMessage = 'Error processing opportunity: ' + e.getMessage();
                }
                
                results.add(result);
            }
            
        } catch (Exception e) {
            DiscountApprovalResult errorResult = new DiscountApprovalResult();
            errorResult.errorMessage = 'System error: ' + e.getMessage();
            results.add(errorResult);
        }
        
        return results;
    }
    
    private static Decimal calculateRiskScore(Opportunity opp, AggregateResult accountHistory) {
        Decimal riskScore = 0;
        
        // Base discount risk (0-40 points)
        if (opp.Discount_Percentage__c != null) {
            riskScore += (opp.Discount_Percentage__c * 2); // 20% discount = 40 points
        }
        
        // Deal size risk (0-20 points)
        if (opp.Amount != null) {
            Decimal normalizedAmount = convertToUSD(opp.Amount, opp.CurrencyIsoCode);
            if (normalizedAmount > 1000000) {
                riskScore += 20;
            } else if (normalizedAmount > 500000) {
                riskScore += 15;
            } else if (normalizedAmount > 100000) {
                riskScore += 10;
            }
        }
        
        // Account risk factors (0-25 points)
        if (opp.Account != null) {
            // Credit rating risk
            if (opp.Account.Credit_Rating__c == 'Poor') {
                riskScore += 15;
            } else if (opp.Account.Credit_Rating__c == 'Fair') {
                riskScore += 10;
            } else if (opp.Account.Credit_Rating__c == 'Good') {
                riskScore += 5;
            }
            
            // Revenue size risk
            if (opp.Account.Annual_Revenue__c != null && opp.Account.Annual_Revenue__c < 1000000) {
                riskScore += 10;
            }
        }
        
        // Historical discount pattern (0-15 points)
        if (accountHistory != null) {
            Decimal avgHistoricalDiscount = (Decimal)accountHistory.get('avgDiscount');
            if (avgHistoricalDiscount != null && opp.Discount_Percentage__c != null) {
                if (opp.Discount_Percentage__c > (avgHistoricalDiscount * 1.5)) {
                    riskScore += 15; // Significantly higher than historical average
                } else if (opp.Discount_Percentage__c > (avgHistoricalDiscount * 1.2)) {
                    riskScore += 10;
                }
            }
        }
        
        return Math.min(riskScore, 100); // Cap at 100
    }
    
    private static Decimal getRegionalThreshold(String region) {
        if (region == 'North America') {
            return 20.0;
        } else if (region == 'EMEA') {
            return 15.0;
        } else if (region == 'APAC') {
            return 12.0;
        } else {
            return 10.0; // Default conservative threshold
        }
    }
    
    private static Map<String, Id> getRegionalApprovers() {
        Map<String, Id> approverMap = new Map<String, Id>();
        
        // Query users with regional approval roles
        for (User u : [SELECT Id, Region__c FROM User 
                      WHERE IsActive = true AND Profile.Name LIKE '%Sales Manager%'
                      AND Region__c != null]) {
            approverMap.put(u.Region__c, u.Id);
        }
        
        return approverMap;
    }
    
    private static Decimal convertToUSD(Decimal amount, String currencyCode) {
        // Simplified currency conversion - in production would use real exchange rates
        if (amount == null) return 0;
        
        Map<String, Decimal> exchangeRates = new Map<String, Decimal>{
            'USD' => 1.0,
            'EUR' => 1.1,
            'GBP' => 1.25,
            'CAD' => 0.75,
            'JPY' => 0.007,
            'AUD' => 0.65
        };
        
        Decimal rate = exchangeRates.get(currencyCode);
        return rate != null ? amount * rate : amount;
    }
}
