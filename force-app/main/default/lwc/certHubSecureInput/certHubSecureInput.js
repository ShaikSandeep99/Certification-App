import { LightningElement, api } from 'lwc';
import { FlowAttributeChangeEvent } from 'lightning/flowSupport';

/**
 * Masked voucher-code input for the Assign Voucher screen flow (VCH-02, SEC-04).
 * The value is only passed to the flow (and from there to the Apex action) when both entries match.
 * The flow must not allow Pause, so the code is never saved in a paused interview.
 */
export default class CertHubSecureInput extends LightningElement {
    @api label = 'Voucher code (masked)';
    @api confirmLabel = 'Re-enter code';
    @api value;

    code = '';
    confirmCode = '';
    reveal = false;

    get inputType() {
        return this.reveal ? 'text' : 'password';
    }

    get toggleLabel() {
        return this.reveal ? 'Hide code' : 'Show code';
    }

    handleCode(event) {
        this.code = event.target.value || '';
        this.publish();
    }

    handleConfirm(event) {
        this.confirmCode = event.target.value || '';
        this.publish();
    }

    toggle() {
        this.reveal = !this.reveal;
    }

    publish() {
        const matched = this.code && this.code === this.confirmCode ? this.code.trim() : null;
        this.dispatchEvent(new FlowAttributeChangeEvent('value', matched));
    }

    @api
    validate() {
        const trimmed = (this.code || '').trim();
        if (!trimmed) {
            return { isValid: false, errorMessage: 'Enter the voucher code from the vendor portal.' };
        }
        if (trimmed.length < 4 || trimmed.length > 64) {
            return { isValid: false, errorMessage: 'The voucher code must be 4 to 64 characters.' };
        }
        if (this.code !== this.confirmCode) {
            return { isValid: false, errorMessage: 'The two codes do not match.' };
        }
        return { isValid: true };
    }
}
