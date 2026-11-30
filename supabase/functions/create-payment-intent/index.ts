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
const APP_URL = Deno.env.get("APP_URL") || ""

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

    const { requestId } = await req.json()
    if (typeof requestId !== "string" || !requestId) {
      return new Response(JSON.stringify({ error: "A valid requestId is required" }), {
        status: 400,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    if (!SUPABASE_URL || !SUPABASE_SERVICE_KEY || !STRIPE_SECRET_KEY || !APP_URL) {
      console.error("Payment function is missing required server configuration")
      return new Response(JSON.stringify({ error: "Payment service is not configured" }), {
        status: 503,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    const appUrl = new URL(APP_URL)
    if (appUrl.protocol !== "https:" && appUrl.hostname !== "localhost") {
      throw new Error("APP_URL must use HTTPS")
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
      .select("id, user_id, quantity, payment_status, document_types(name, price)")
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
    if (["completed", "paid"].includes(String(request.payment_status).toLowerCase())) {
      return new Response(JSON.stringify({ error: "This request has already been paid" }), {
        status: 409,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    const documentType = request.document_types
    const unitPrice = Number(documentType?.price)
    const quantity = Number(request.quantity)
    const amountInMinorUnits = Math.round(unitPrice * 100)
    if (!Number.isFinite(unitPrice) || unitPrice <= 0 ||
      !Number.isSafeInteger(quantity) || quantity <= 0 ||
      !Number.isSafeInteger(amountInMinorUnits) || amountInMinorUnits <= 0) {
      return new Response(JSON.stringify({ error: "Request has an invalid payment amount" }), {
        status: 400,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    const checkoutParams = new URLSearchParams()
    checkoutParams.set("mode", "payment")
    checkoutParams.set("payment_method_types[0]", "card")
    checkoutParams.set("client_reference_id", request.id)
    checkoutParams.set("success_url", `${appUrl.origin}/checkout?session_id={CHECKOUT_SESSION_ID}&requestId=${encodeURIComponent(request.id)}`)
    checkoutParams.set("cancel_url", `${appUrl.origin}/dashboard`)
    checkoutParams.set("line_items[0][price_data][currency]", "php")
    checkoutParams.set("line_items[0][price_data][product_data][name]", documentType.name)
    checkoutParams.set("line_items[0][price_data][unit_amount]", String(amountInMinorUnits))
    checkoutParams.set("line_items[0][quantity]", String(quantity))
    checkoutParams.set("metadata[request_id]", request.id)
    checkoutParams.set("metadata[user_id]", user.id)
    checkoutParams.set("payment_intent_data[metadata][request_id]", request.id)
    checkoutParams.set("payment_intent_data[metadata][user_id]", user.id)

    const stripeResponse = await fetch("https://api.stripe.com/v1/checkout/sessions", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${STRIPE_SECRET_KEY}`,
        "Content-Type": "application/x-www-form-urlencoded",
        "Idempotency-Key": request.id,
      },
      body: checkoutParams,
    })
    const checkoutSession = await stripeResponse.json()
    if (!stripeResponse.ok || typeof checkoutSession.url !== "string") {
      console.error("Stripe Checkout session creation failed:", checkoutSession.error?.type || stripeResponse.status)
      return new Response(JSON.stringify({ error: "Unable to start checkout" }), {
        status: 502,
        headers: { "Content-Type": "application/json", ...corsHeaders },
      })
    }

    return new Response(JSON.stringify({ success: true, url: checkoutSession.url }), {
      status: 200,
      headers: { "Content-Type": "application/json", ...corsHeaders },
    })
  } catch (error) {
    console.error("Payment setup error:", error instanceof Error ? error.message : "Unknown error")
    return new Response(JSON.stringify({ error: "Unable to start checkout" }), {
      status: 500,
      headers: { "Content-Type": "application/json", ...corsHeaders },
    })
  }
})
