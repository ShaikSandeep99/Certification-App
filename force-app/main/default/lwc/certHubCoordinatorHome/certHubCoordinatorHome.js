import { LightningElement } from 'lwc';
import getHomeData from '@salesforce/apex/CertHubHomeController.getHomeData';

const SECTIONS = [
    { key: 'pendingApprovals', title: 'Pending approvals', infoLabel: 'Waiting', viewAll: '/lightning/o/Voucher_Request__c/list?filterName=Pending_Approval' },
    { key: 'awaitingVoucher', title: 'Requests awaiting a voucher', infoLabel: 'Preferred date', viewAll: '/lightning/o/Voucher_Request__c/list?filterName=Awaiting_Voucher' },
    { key: 'vouchersExpiring', title: 'Vouchers expiring soon', infoLabel: 'Expires', viewAll: '/lightning/o/Exam_Voucher__c/list?filterName=All_Vouchers' },
    { key: 'certsExpiring', title: 'Certifications expiring soon', infoLabel: 'Expiry', viewAll: '/lightning/o/Employee_Certification__c/list?filterName=All_Employee_Certifications' },
    { key: 'resultsOverdue', title: 'Results overdue', infoLabel: 'Exam / reminders', viewAll: '/lightning/o/Voucher_Request__c/list?filterName=All_Requests' },
    { key: 'toVerify', title: 'Verifications to do', infoLabel: '', viewAll: '/lightning/o/Employee_Certification__c/list?filterName=To_Verify' }
];

/** CertHub Coordinator Home (C01, RPT-04): work queues and the Register Employee flow. */
export default class CertHubCoordinatorHome extends LightningElement {
    data;
    error;
    loading = true;
    showRegister = false;

    connectedCallback() {
        this.load();
    }

    async load() {
        this.loading = true;
        this.error = undefined;
        try {
            this.data = await getHomeData();
        } catch (e) {
            this.error = (e && e.body && e.body.message) || 'Could not load the CertHub Home data.';
        } finally {
            this.loading = false;
        }
    }

    get greeting() {
        const hour = new Date().getHours();
        const part = hour < 12 ? 'Good morning' : hour < 17 ? 'Good afternoon' : 'Good evening';
        return this.data && this.data.firstName ? `${part}, ${this.data.firstName}` : part;
    }

    get sections() {
        const d = this.data || {};
        return SECTIONS.map((s) => {
            const rows = (d[s.key] || []).map((r) => ({
                ...r,
                url: `/${r.id}`,
                info: r.status ? `${r.status} · ${r.info}` : r.info || '',
                infoClass: r.warn ? 'slds-truncate slds-text-color_error' : 'slds-truncate'
            }));
            return { ...s, rows, count: rows.length, empty: rows.length === 0 };
        });
    }

    refresh() {
        this.load();
    }

    openRegister() {
        this.showRegister = true;
    }

    closeRegister() {
        this.showRegister = false;
        this.load();
    }

    handleFlowStatus(event) {
        if (event.detail.status === 'FINISHED' || event.detail.status === 'FINISHED_SCREEN') {
            this.closeRegister();
        }
    }
}
