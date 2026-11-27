import { LightningElement, api, wire } from 'lwc';
import getDetails from '@salesforce/apex/OrderLinesController.getDetails';

const COLUMNS = [
    { label: 'Line', fieldName: 'id' },
    { label: 'Type', fieldName: 'type' },
    { label: 'Status', fieldName: 'status' },
    { label: 'Amount', fieldName: 'amount', type: 'number', typeAttributes: { minimumFractionDigits: 2 } },
    { label: 'Currency', fieldName: 'currencyCode' }
];

export default class OrderLines extends LightningElement {
    @api recordId;
    columns = COLUMNS;

    @wire(getDetails, { recordId: '$recordId' })
    details;
}
