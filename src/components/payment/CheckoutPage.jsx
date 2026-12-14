import { useState, useEffect } from 'react'
import { useSearchParams, useNavigate } from 'react-router-dom'
import { supabase } from '../../lib/supabase'
import LoadingSpinner from '../shared/LoadingSpinner'
import { CheckCircle, AlertCircle } from 'lucide-react'

export default function CheckoutPage() {
  const [searchParams] = useSearchParams()
  const navigate = useNavigate()
  const paymentsEnabled = import.meta.env.VITE_PAYMENTS_ENABLED === 'true'
  const [paymentStatus, setPaymentStatus] = useState(paymentsEnabled ? 'processing' : 'disabled')
  const [error, setError] = useState('')
  const [requestId, setRequestId] = useState('')

  useEffect(() => {
    if (!paymentsEnabled) {
      return
    }

    const verifyPayment = async () => {
      try {
        const checkoutSessionId = searchParams.get('session_id')
        const reqId = searchParams.get('requestId')
        
        if (!checkoutSessionId || !reqId) {
          setError('Invalid payment parameters')
          setPaymentStatus('failed')
          return
        }

        setRequestId(reqId)

        // Get the current auth session
        const { data: { session } } = await supabase.auth.getSession()
        if (!session?.access_token) {
          setError('Please sign in with the account that created this request.')
          setPaymentStatus('failed')
          return
        }

        // Call backend to verify the payment
        const supabaseUrl = import.meta.env.VITE_SUPABASE_URL
        const headers = {
          'Content-Type': 'application/json',
          'apikey': import.meta.env.VITE_SUPABASE_ANON_KEY,
          'Authorization': `Bearer ${session.access_token}`,
        }

        const response = await fetch(`${supabaseUrl}/functions/v1/verify-payment`, {
          method: 'POST',
          headers: headers,
          body: JSON.stringify({
            checkoutSessionId,
            requestId: reqId
          })
        })

        const data = await response.json()

        if (!response.ok) {
          console.error('Payment verification failed:', data)
          setError(data.error || 'Payment verification failed')
          setPaymentStatus('failed')
          return
        }

        // Payment successful
        setPaymentStatus('success')

        // Auto-redirect to dashboard after 3 seconds
        setTimeout(() => {
          navigate('/dashboard')
        }, 3000)
      } catch (err) {
        console.error('Payment verification error:', err)
        setError(err.message || 'Failed to verify payment')
        setPaymentStatus('failed')
      }
    }

    verifyPayment()
  }, [searchParams, navigate, paymentsEnabled])

  return (
    <div className="min-h-screen bg-gradient-to-b from-blue-50 to-white flex items-center justify-center p-4">
      <div className="max-w-md w-full">
        {paymentStatus === 'disabled' && (
          <div className="bg-white rounded-lg shadow-lg p-8 text-center">
            <div className="flex justify-center mb-4">
              <div className="bg-amber-100 rounded-full p-4">
                <AlertCircle className="w-12 h-12 text-amber-600" />
              </div>
            </div>
            <h2 className="text-2xl font-bold text-gray-900 mb-2">Online Payment Not Enabled</h2>
            <p className="text-gray-600 mb-6">
              This barangay currently collects fees in person. Please pay at the barangay hall
              and present your tracking number.
            </p>
            <button
              onClick={() => navigate('/dashboard')}
              className="w-full px-4 py-3 bg-dark-800 text-white rounded-lg hover:bg-accent-600 font-medium transition-colors"
            >
              Back to Dashboard
            </button>
          </div>
        )}

        {paymentStatus === 'processing' && (
          <div className="text-center">
            <LoadingSpinner />
            <h2 className="mt-6 text-2xl font-bold text-gray-900">Verifying Payment</h2>
            <p className="mt-2 text-gray-600">Please wait while we verify your payment...</p>
          </div>
        )}

        {paymentStatus === 'success' && (
          <div className="bg-white rounded-lg shadow-lg p-8 text-center">
            <div className="flex justify-center mb-4">
              <div className="bg-green-100 rounded-full p-4">
                <CheckCircle className="w-12 h-12 text-green-600" />
              </div>
            </div>
            <h2 className="text-2xl font-bold text-gray-900 mb-2">Payment Successful!</h2>
            <p className="text-gray-600 mb-6">
              Your payment has been processed successfully. Your request is now being reviewed.
            </p>
            <div className="bg-green-50 border border-green-200 rounded-lg p-4 mb-6">
              <p className="text-sm text-green-800">
                <span className="font-semibold">Request ID:</span> {requestId}
              </p>
            </div>
            <p className="text-sm text-gray-500 mb-4">
              You will be redirected to your dashboard in a few seconds...
            </p>
            <button
              onClick={() => navigate('/dashboard')}
              className="w-full px-4 py-3 bg-dark-800 text-white rounded-lg hover:bg-accent-600 font-medium transition-colors"
            >
              Go to Dashboard Now
            </button>
          </div>
        )}

        {paymentStatus === 'failed' && (
          <div className="bg-white rounded-lg shadow-lg p-8">
            <div className="flex justify-center mb-4">
              <div className="bg-red-100 rounded-full p-4">
                <AlertCircle className="w-12 h-12 text-red-600" />
              </div>
            </div>
            <h2 className="text-2xl font-bold text-gray-900 mb-2 text-center">Payment Failed</h2>
            <div className="bg-red-50 border border-red-200 rounded-lg p-4 mb-6">
              <p className="text-sm text-red-800">{error}</p>
            </div>
            <div className="space-y-3">
              <button
                onClick={() => navigate('/new-request')}
                className="w-full px-4 py-3 bg-dark-800 text-white rounded-lg hover:bg-accent-600 font-medium transition-colors"
              >
                Try Again
              </button>
              <button
                onClick={() => navigate('/dashboard')}
                className="w-full px-4 py-3 bg-white border-2 border-gray-300 text-dark-700 hover:bg-gray-50 rounded-lg font-medium transition-colors"
              >
                Return to Dashboard
              </button>
            </div>
          </div>
        )}
      </div>
    </div>
  )
}
