# Supabase Edge Functions Setup

The payment system uses Supabase Edge Functions to handle payment creation and verification.

## Functions Created

1. **create-payment-intent** - Authenticates the resident, calculates the amount from the request, and creates a Stripe Checkout Session
2. **verify-payment** - Authenticates the resident and verifies the completed Checkout Session with Stripe before updating records

## Deploying Edge Functions

### Prerequisites
- Supabase CLI installed: `npm install -g supabase`
- Connected to your Supabase project

### Steps

1. **Initialize Supabase locally (if not already done)**
   ```bash
   supabase init
   ```

2. **Login to Supabase**
   ```bash
   supabase login
   ```

3. **Link your project**
   ```bash
   supabase link --project-ref your-project-ref
   ```

4. **Deploy the Edge Functions**
   ```bash
   supabase functions deploy create-payment-intent
   supabase functions deploy verify-payment
   ```

5. **Verify deployment**
   ```bash
   supabase functions list
   ```

## Testing

Once deployed, the payment flow will:
1. User fills form → clicks "Submit Request"
2. Request created in database → Payment modal appears
3. User clicks "Pay" → Frontend calls `/functions/v1/create-payment-intent`
4. Backend verifies ownership and creates a Stripe Checkout Session using the server-side document price
5. Frontend redirects to Stripe-hosted checkout
6. On success, the checkout page calls `/functions/v1/verify-payment`
7. Backend retrieves the session from Stripe and checks its owner, request, amount, and paid status
8. Only a verified payment is recorded as completed

## Environment Variables

The Edge Functions use these Supabase environment variables:
- `SUPABASE_URL` - Your Supabase project URL
- `SUPABASE_SERVICE_ROLE_KEY` - Your Supabase service role key (for backend)

These are automatically available in Edge Functions.

Add the Stripe secret and the public application URL as Supabase secrets:

```bash
supabase secrets set STRIPE_SECRET_KEY=sk_live_...
supabase secrets set APP_URL=https://your-app.example
```

Use your Stripe test secret (`sk_test_...`) for development. Never put the Stripe secret in frontend environment variables or commit it to the repository. Payment endpoints return an error until both secrets are configured.
