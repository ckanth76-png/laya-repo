@isTest
private class DiscountApprovalHandler_Test {
    @TestSetup
    static void setup() {
        // Create test users for regional approval
        Profile salesProfile = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User usManager = new User(
            FirstName = 'US',
            LastName = 'Manager',
            Email = 'usmanager@test.com',
            Username = 'usmanager@testorg.com',
            Alias = 'usmgr',
            TimeZoneSidKey = 'America/New_York',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            ProfileId = salesProfile.Id
        );
        User euManager = new User(
            FirstName = 'EU',
            LastName = 'Manager',
            Email = 'eumanager@test.com',
            Username = 'eumanager@testorg.com',
            Alias = 'eumgr',
            TimeZoneSidKey = 'Europe/London',
            LocaleSidKey = 'en_GB',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            ProfileId = salesProfile.Id
        );
        insert new List<User>{usManager, euManager};
        
        // Create test accounts with different regions
        List<Account> accounts = new List<Account>{
            new Account(Name = 'US Corp', Region__c = 'North America', BillingCountry = 'United States'),
            new Account(Name = 'EU Ltd', Region__c = 'Europe', BillingCountry = 'Germany'),
            new Account(Name = 'APAC Inc', Region__c = 'Asia Pacific', BillingCountry = 'Singapore'),
            new Account(Name = 'Global Enterprise', Region__c = 'North America', BillingCountry = 'Canada')
        };
        insert accounts;
        
        // Create regional approval metadata
        insert new List<Regional_Approval_Threshold__mdt>{
            new Regional_Approval_Threshold__mdt(
                Label = 'North America High Risk',
                DeveloperName = 'North_America_High_Risk',
                Region__c = 'North America',
                Max_Auto_Approval_Discount__c = 15.0,
                Approval_Manager_Id__c = usManager.Id
            ),
            new Regional_Approval_Threshold__mdt(
                Label = 'Europe High Risk',
                DeveloperName = 'Europe_High_Risk',
                Region__c = 'Europe',
                Max_Auto_Approval_Discount__c = 10.0,
                Approval_Manager_Id__c = euManager.Id
            )
        };
    }
    
    @isTest
    static void testBulkProcessing() {
        List<Account> accounts = [SELECT Id FROM Account LIMIT 4];
        List<Opportunity> opportunities = new List<Opportunity>();
        
        // Create 250 opportunities for bulk testing
        for (Integer i = 0; i < 250; i++) {
            opportunities.add(new Opportunity(
                Name = 'Bulk Test Opp ' + i,
                AccountId = accounts[Math.mod(i, 4)].Id,
                StageName = 'Negotiation/Review',
                CloseDate = Date.today().addDays(30),
                Amount = 100000,
                Requested_Discount_Percent__c = 12.0,
                CurrencyIsoCode = 'USD'
            ));
        }
        insert opportunities;
        
        Test.startTest();
        Integer beforeQueries = Limits.getQueries();
        Integer beforeDML = Limits.getDmlStatements();
        
        DiscountApprovalHandler.processDiscountRequests(opportunities);
        
        Test.stopTest();
        
        // Verify governor limit compliance
        Integer afterQueries = Limits.getQueries();
        Integer afterDML = Limits.getDmlStatements();
        System.assert(afterQueries - beforeQueries <= 5, 'Should use minimal SOQL queries for bulk processing');
        System.assert(afterDML - beforeDML <= 3, 'Should use minimal DML operations for bulk processing');
        
        // Verify all opportunities were processed
        List<Opportunity> processed = [SELECT Id, Risk_Score__c FROM Opportunity WHERE Risk_Score__c != null];
        System.assertEquals(250, processed.size(), 'All opportunities should have risk scores calculated');
    }
    
    @isTest
    static void testHighRiskDiscountApproval() {
        Account usAccount = [SELECT Id, Region__c FROM Account WHERE Region__c = 'North America' LIMIT 1];
        User usManager = [SELECT Id FROM User WHERE FirstName = 'US' LIMIT 1];
        
        Opportunity highRiskOpp = new Opportunity(
            Name = 'High Risk Discount',
            AccountId = usAccount.Id,
            StageName = 'Negotiation/Review',
            CloseDate = Date.today().addDays(15),
            Amount = 500000,
            Requested_Discount_Percent__c = 25.0,
            CurrencyIsoCode = 'USD'
        );
        insert highRiskOpp;
        
        Test.startTest();
        DiscountApprovalHandler.processDiscountRequests(new List<Opportunity>{highRiskOpp});
        Test.stopTest();
        
        Opportunity result = [SELECT Risk_Score__c, Discount_Approved__c, Approver_ID__c 
                             FROM Opportunity WHERE Id = :highRiskOpp.Id];
        
        System.assert(result.Risk_Score__c >= 70, 'High discount percentage should result in high risk score');
        System.assertEquals(false, result.Discount_Approved__c, 'High risk discount should not be auto-approved');
        System.assertEquals(usManager.Id, result.Approver_ID__c, 'Should assign correct regional approver');
    }
    
    @isTest
    static void testLowRiskAutoApproval() {
        Account euAccount = [SELECT Id, Region__c FROM Account WHERE Region__c = 'Europe' LIMIT 1];
        
        Opportunity lowRiskOpp = new Opportunity(
            Name = 'Low Risk Discount',
            AccountId = euAccount.Id,
            StageName = 'Proposal/Price Quote',
            CloseDate = Date.today().addDays(45),
            Amount = 50000,
            Requested_Discount_Percent__c = 5.0,
            CurrencyIsoCode = 'EUR'
        );
        insert lowRiskOpp;
        
        Test.startTest();
        DiscountApprovalHandler.processDiscountRequests(new List<Opportunity>{lowRiskOpp});
        Test.stopTest();
        
        Opportunity result = [SELECT Risk_Score__c, Discount_Approved__c, Approver_ID__c 
                             FROM Opportunity WHERE Id = :lowRiskOpp.Id];
        
        System.assert(result.Risk_Score__c <= 30, 'Low discount and long timeline should result in low risk score');
        System.assertEquals(true, result.Discount_Approved__c, 'Low risk discount should be auto-approved');
        System.assertEquals(null, result.Approver_ID__c, 'Auto-approved discounts should not require approver assignment');
    }
    
    @isTest
    static void testMultiCurrencyHandling() {
        List<Account> accounts = [SELECT Id, Region__c FROM Account];
        List<Opportunity> multiCurrencyOpps = new List<Opportunity>{
            new Opportunity(
                Name = 'USD Opportunity',
                AccountId = accounts[0].Id,
                StageName = 'Negotiation/Review',
                CloseDate = Date.today().addDays(30),
                Amount = 100000,
                Requested_Discount_Percent__c = 15.0,
                CurrencyIsoCode = 'USD'
            ),
            new Opportunity(
                Name = 'EUR Opportunity',
                AccountId = accounts[1].Id,
                StageName = 'Negotiation/Review',
                CloseDate = Date.today().addDays(30),
                Amount = 85000,
                Requested_Discount_Percent__c = 15.0,
                CurrencyIsoCode = 'EUR'
            ),
            new Opportunity(
                Name = 'GBP Opportunity',
                AccountId = accounts[2].Id,
                StageName = 'Negotiation/Review',
                CloseDate = Date.today().addDays(30),
                Amount = 75000,
                Requested_Discount_Percent__c = 15.0,
                CurrencyIsoCode = 'GBP'
            )
        };
        insert multiCurrencyOpps;
        
        Test.startTest();
        DiscountApprovalHandler.processDiscountRequests(multiCurrencyOpps);
        Test.stopTest();
        
        List<Opportunity> results = [SELECT Risk_Score__c, CurrencyIsoCode FROM Opportunity 
                                    WHERE Id IN :multiCurrencyOpps ORDER BY CurrencyIsoCode];
        
        for (Opportunity opp : results) {
            System.assertNotEquals(null, opp.Risk_Score__c, 'Risk score should be calculated regardless of currency: ' + opp.CurrencyIsoCode);
            System.assert(opp.Risk_Score__c > 0, 'Risk score should be positive for all currencies');
        }
    }
    
    @isTest
    static void testMissingAccountData() {
        // Create opportunity without account region data
        Account minimalAccount = new Account(Name = 'Minimal Data Account');
        insert minimalAccount;
        
        Opportunity orphanOpp = new Opportunity(
            Name = 'Orphan Opportunity',
            AccountId = minimalAccount.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(60),
            Amount = 25000,
            Requested_Discount_Percent__c = 8.0,
            CurrencyIsoCode = 'USD'
        );
        insert orphanOpp;
        
        Test.startTest();
        DiscountApprovalHandler.processDiscountRequests(new List<Opportunity>{orphanOpp});
        Test.stopTest();
        
        Opportunity result = [SELECT Risk_Score__c, Discount_Approved__c, Approver_ID__c 
                             FROM Opportunity WHERE Id = :orphanOpp.Id];
        
        System.assertNotEquals(null, result.Risk_Score__c, 'Risk score should still be calculated with missing account data');
        System.assert(result.Risk_Score__c >= 50, 'Missing region data should increase risk score due to unknown territory');
        System.assertEquals(false, result.Discount_Approved__c, 'Unknown region should not auto-approve');
    }
    
    @isTest
    static void testGovernorLimitCompliance() {
        List<Account> accounts = [SELECT Id FROM Account];
        List<Opportunity> edgeCaseOpps = new List<Opportunity>();
        
        // Create opportunities with extreme values to test edge cases
        for (Integer i = 0; i < 150; i++) {
            edgeCaseOpps.add(new Opportunity(
                Name = 'Edge Case ' + i,
                AccountId = accounts[Math.mod(i, accounts.size())].Id,
                StageName = i < 50 ? 'Prospecting' : (i < 100 ? 'Negotiation/Review' : 'Closed Won'),
                CloseDate = Date.today().addDays(Math.mod(i, 90) + 1),
                Amount = (i + 1) * 1000,
                Requested_Discount_Percent__c = Math.mod(i, 40) + 1,
                CurrencyIsoCode = Math.mod(i, 3) == 0 ? 'USD' : (Math.mod(i, 3) == 1 ? 'EUR' : 'GBP')
            ));
        }
        insert edgeCaseOpps;
        
        Test.startTest();
        Integer startCPU = Limits.getCpuTime();
        Integer startHeap = Limits.getHeapSize();
        
        DiscountApprovalHandler.processDiscountRequests(edgeCaseOpps);
        
        Integer endCPU = Limits.getCpuTime();
        Integer endHeap = Limits.getHeapSize();
        Test.stopTest();
        
        // Verify CPU and heap usage is reasonable
        System.assert(endCPU - startCPU < 8000, 'CPU usage should be under 8 seconds for 150 records');
        System.assert(endHeap < 4000000, 'Heap usage should be under 4MB');
        
        // Verify all records processed correctly
        List<Opportunity> processed = [SELECT Risk_Score__c FROM Opportunity 
                                      WHERE Id IN :edgeCaseOpps AND Risk_Score__c != null];
        System.assertEquals(150, processed.size(), 'All edge case opportunities should be processed');
        
        // Verify risk scores are within expected range
        for (Opportunity opp : processed) {
            System.assert(opp.Risk_Score__c >= 0 && opp.Risk_Score__c <= 100, 
                         'Risk score should be between 0-100: ' + opp.Risk_Score__c);
        }
    }
}
