import { serve } from "https://deno.land/std@0.168.0/http/server.ts"
import { createClient } from "https://esm.sh/@supabase/supabase-js@2"

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
}

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") || ""
const SUPABASE_SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || ""
const STRIPE_SECRET_KEY = Deno.env.get("STRIPE_SECRET_KEY") || ""

serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders })
  }

  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: "Method not allowed" }), {
      status: 405,
      headers: { "Content-Type": "application/json", ...corsHeaders },
    })
  }

  try {
    const authHeader = req.headers.get("authorization")
    const token = authHeader?.match(/^Bearer\s+(.+)$/i)?.[1]
    if (!token) {
      return new Response(JSON.stringify({ error: "Unauthorized" }), {
        status: 401,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    const { checkoutSessionId, requestId } = await req.json()
    if (typeof checkoutSessionId !== "string" || !checkoutSessionId ||
      typeof requestId !== "string" || !requestId) {
      return new Response(JSON.stringify({ error: "A checkoutSessionId and requestId are required" }), {
        status: 400,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    if (!SUPABASE_URL || !SUPABASE_SERVICE_KEY || !STRIPE_SECRET_KEY) {
      console.error("Payment verification is missing required server configuration")
      return new Response(JSON.stringify({ error: "Payment service is not configured" }), {
        status: 503,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY)
    const { data: { user }, error: authError } = await supabase.auth.getUser(token)
    if (authError || !user) {
      return new Response(JSON.stringify({ error: "Unauthorized" }), {
        status: 401,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    const { data: request, error: requestError } = await supabase
      .from("requests")
      .select("id, user_id, quantity, payment_status, stripe_payment_intent_id, document_types(name, price)")
      .eq("id", requestId)
      .eq("user_id", user.id)
      .maybeSingle()

    if (requestError) {
      console.error("Request lookup failed:", requestError.message)
      return new Response(JSON.stringify({ error: "Unable to load request" }), {
        status: 500,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }
    if (!request) {
      return new Response(JSON.stringify({ error: "Request not found" }), {
        status: 404,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    const stripeResponse = await fetch(
      `https://api.stripe.com/v1/checkout/sessions/${encodeURIComponent(checkoutSessionId)}`,
      { headers: { Authorization: `Bearer ${STRIPE_SECRET_KEY}` } },
    )
    const checkoutSession = await stripeResponse.json()
    if (!stripeResponse.ok) {
      console.error("Stripe Checkout session lookup failed:", checkoutSession.error?.type || stripeResponse.status)
      return new Response(JSON.stringify({ error: "Unable to verify payment" }), {
        status: 502,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    const documentType = request.document_types
    const unitPrice = Number(documentType?.price)
    const quantity = Number(request.quantity)
    const expectedAmount = Math.round(unitPrice * 100) * quantity
    const metadata = checkoutSession.metadata || {}
    const paymentIntentId = typeof checkoutSession.payment_intent === "string"
      ? checkoutSession.payment_intent
      : checkoutSession.payment_intent?.id

    if (checkoutSession.mode !== "payment" ||
      checkoutSession.status !== "complete" ||
      checkoutSession.payment_status !== "paid" ||
      checkoutSession.client_reference_id !== request.id ||
      metadata.request_id !== request.id ||
      metadata.user_id !== user.id ||
      checkoutSession.currency !== "php" ||
      checkoutSession.amount_total !== expectedAmount ||
      !paymentIntentId) {
      return new Response(JSON.stringify({ error: "Payment could not be verified" }), {
        status: 409,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    const requestPaymentStatus = String(request.payment_status || "").toLowerCase()
    const paymentAlreadyCompleted = ["completed", "paid"].includes(requestPaymentStatus)
    if (paymentAlreadyCompleted && request.stripe_payment_intent_id !== paymentIntentId) {
      return new Response(JSON.stringify({ error: "This request has already been paid" }), {
        status: 409,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    const paymentDate = new Date().toISOString()
    const { error: paymentError } = await supabase
      .from("payments")
      .upsert({
        request_id: request.id,
        user_id: user.id,
        stripe_payment_intent_id: paymentIntentId,
        amount_php: checkoutSession.amount_total / 100,
        currency: "PHP",
        payment_method: "card",
        payment_status: "completed",
        payment_date: paymentDate,
        description: `Payment for ${documentType.name}`,
        metadata: { checkout_session_id: checkoutSession.id },
        updated_at: paymentDate,
      }, { onConflict: "stripe_payment_intent_id" })

    if (paymentError) {
      console.error("Payment record update failed:", paymentError.message)
      return new Response(JSON.stringify({ error: "Unable to record payment" }), {
        status: 500,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    if (!paymentAlreadyCompleted) {
      let requestUpdate = supabase
        .from("requests")
        .update({
          payment_status: "completed",
          stripe_payment_intent_id: paymentIntentId,
          payment_date: paymentDate,
        })
        .eq("id", request.id)
        .eq("user_id", user.id)

      requestUpdate = request.payment_status === null
        ? requestUpdate.is("payment_status", null)
        : requestUpdate.eq("payment_status", request.payment_status)

      const { data: updatedRequest, error: requestUpdateError } = await requestUpdate
        .select("id")
        .maybeSingle()
      if (requestUpdateError) {
        console.error("Request payment update failed:", requestUpdateError.message)
        return new Response(JSON.stringify({ error: "Unable to update request payment status" }), {
          status: 500,
          headers: { "Content-Type": "application/json", ...corsHeaders },
        })
      }
      if (!updatedRequest) {
        return new Response(JSON.stringify({ error: "This request has already been paid" }), {
          status: 409,
          headers: { "Content-Type": "application/json", ...corsHeaders },
        })
      }
    }

    return new Response(JSON.stringify({
      success: true,
      paymentStatus: "completed",
      message: "Payment verified and request updated successfully",
    }), {
      status: 200,
      headers: { "Content-Type": "application/json", ...corsHeaders },
    })
  } catch (error) {
    console.error("Payment verification error:", error instanceof Error ? error.message : "Unknown error")
    return new Response(JSON.stringify({ error: "Unable to verify payment" }), {
      status: 500,
      headers: { "Content-Type": "application/json", ...corsHeaders },
    })
  }
})
