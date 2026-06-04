import { LightningElement, api, wire, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import getProductsWithStock from '@salesforce/apex/AdvancedProductController.getProductsWithStock';
import saveOrderItems from '@salesforce/apex/AdvancedProductController.saveOrderItems';
import validateAllocation from '@salesforce/apex/AdvancedProductController.validateAllocation';

const SEARCH_DELAY = 300;

export default class AdvancedProductSelector extends LightningElement {
  @api recordId;
  
  @track searchTerm = '';
  @track selectedWarehouse = '';
  @track products = [];
  @track allocations = new Map();
  
  isLoading = false;
  isSaving = false;
  errorMessage = '';
  canOverrideHolds = false;
  searchTimeout;
  _searchResult;

  @wire(getProductsWithStock, { searchTerm: '$searchTerm', warehouseFilter: '$selectedWarehouse' })
  wiredProductsWithStock(result) {
    this._searchResult = result;
    const { data, error } = result;
    
    if (data) {
      this.products = data.map(product => ({
        ...product,
        TotalAllocated: 0,
        LineTotal: 0,
        StockRecords: product.StockRecords ? product.StockRecords.map(stock => ({
          ...stock,
          AllocatedQuantity: 0
        })) : []
      }));
      this.errorMessage = '';
    } else if (error) {
      this.errorMessage = this.getErrorMessage(error);
      this.products = [];
    }
    
    this.isLoading = false;
  }

  get warehouseOptions() {
    const warehouses = new Set();
    this.products.forEach(product => {
      product.StockRecords?.forEach(stock => {
        if (stock.WarehouseName) {
          warehouses.add(stock.WarehouseName);
        }
      });
    });
    
    const options = [{ label: 'All Warehouses', value: '' }];
    warehouses.forEach(warehouse => {
      options.push({ label: warehouse, value: warehouse });
    });
    
    return options;
  }

  get filteredProducts() {
    return this.products.filter(product => {
      if (!this.selectedWarehouse) return true;
      return product.StockRecords?.some(stock => 
        stock.WarehouseName === this.selectedWarehouse
      );
    });
  }

  get hasProducts() {
    return !this.isLoading && !this.errorMessage && this.filteredProducts.length > 0;
  }

  get showNoResults() {
    return !this.isLoading && !this.errorMessage && this.filteredProducts.length === 0 && this.searchTerm;
  }

  get hasAllocations() {
    return this.products.some(product => product.TotalAllocated > 0);
  }

  get totalItems() {
    return this.products.filter(product => product.TotalAllocated > 0).length;
  }

  get totalQuantity() {
    return this.products.reduce((total, product) => total + (product.TotalAllocated || 0), 0);
  }

  get totalAmount() {
    return this.products.reduce((total, product) => total + (product.LineTotal || 0), 0);
  }

  handleSearchChange(event) {
    const searchTerm = event.target.value;
    
    if (this.searchTimeout) {
      clearTimeout(this.searchTimeout);
    }
    
    this.searchTimeout = setTimeout(() => {
      this.searchTerm = searchTerm;
      this.isLoading = true;
    }, SEARCH_DELAY);
  }

  handleWarehouseChange(event) {
    this.selectedWarehouse = event.target.value;
    this.isLoading = true;
  }

  handleQuantityChange(event) {
    const stockId = event.target.dataset.stockId;
    const quantity = parseInt(event.target.value) || 0;
    
    this.updateStockAllocation(stockId, quantity);
  }

  handleMaxQuantity(event) {
    const stockId = event.target.dataset.stockId;
    const stock = this.findStockById(stockId);
    
    if (stock) {
      this.updateStockAllocation(stockId, stock.AvailableQuantity);
    }
  }

  updateStockAllocation(stockId, quantity) {
    const stock = this.findStockById(stockId);
    
    if (stock) {
      stock.AllocatedQuantity = Math.min(quantity, stock.AvailableQuantity);
      this.recalculateProductTotals();
      this.products = [...this.products];
    }
  }

  findStockById(stockId) {
    for (const product of this.products) {
      const stock = product.StockRecords?.find(s => s.Id === stockId);
      if (stock) return stock;
    }
    return null;
  }

  recalculateProductTotals() {
    this.products.forEach(product => {
      const totalAllocated = product.StockRecords?.reduce(
        (total, stock) => total + (stock.AllocatedQuantity || 0), 0
      ) || 0;
      
      product.TotalAllocated = totalAllocated;
      product.LineTotal = totalAllocated * (product.UnitPrice || 0);
    });
  }

  async handleSaveAllocations() {
    const allocations = this.buildAllocationData();
    
    if (allocations.length === 0) {
      this.showToast('Warning', 'Please allocate quantities before saving', 'warning');
      return;
    }
    
    // Validate allocations before saving
    try {
      const isValid = await validateAllocation({ allocations });
      if (!isValid) {
        this.showToast('Error', 'Invalid allocation quantities detected', 'error');
        return;
      }
    } catch (error) {
      this.showToast('Error', this.getErrorMessage(error), 'error');
      return;
    }
    
    this.isSaving = true;
    
    try {
      await saveOrderItems({ 
        orderId: this.recordId, 
        allocations: allocations 
      });
      
      this.showToast('Success', `Added ${allocations.length} product(s) to order`, 'success');
      this.resetAllocations();
      await this.refreshData();
    } catch (error) {
      this.showToast('Error', this.getErrorMessage(error), 'error');
    } finally {
      this.isSaving = false;
    }
  }

  buildAllocationData() {
    const allocations = [];
    
    this.products.forEach(product => {
      product.StockRecords?.forEach(stock => {
        if (stock.AllocatedQuantity > 0) {
          allocations.push({
            productId: product.Id,
            stockId: stock.Id,
            quantity: stock.AllocatedQuantity,
            unitPrice: product.UnitPrice || 0,
            warehouseId: stock.WarehouseId,
            lotNumber: stock.LotNumber
          });
        }
      });
    });
    
    return allocations;
  }

  resetAllocations() {
    this.products.forEach(product => {
      product.StockRecords?.forEach(stock => {
        stock.AllocatedQuantity = 0;
      });
      product.TotalAllocated = 0;
      product.LineTotal = 0;
    });
    
    this.products = [...this.products];
  }

  async refreshData() {
    try {
      await refreshApex(this._searchResult);
    } catch (error) {
      this.errorMessage = this.getErrorMessage(error);
    }
  }

  handleCancel() {
    this.dispatchEvent(new CustomEvent('cancel'));
  }

  getErrorMessage(error) {
    if (error?.body?.message) {
      return error.body.message;
    }
    if (error?.message) {
      return error.message;
    }
    if (typeof error === 'string') {
      return error;
    }
    return 'An unexpected error occurred';
  }

  showToast(title, message, variant) {
    this.dispatchEvent(new ShowToastEvent({
      title: title,
      message: message,
      variant: variant
    }));
  }

  connectedCallback() {
    this.isLoading = true;
  }
}
