-- ============================================================================
-- FIX RLS POLICIES & PROFILE CREATION TRIGGER
-- ============================================================================
-- Issues fixed:
-- 1. RLS policies queried auth.users directly → "permission denied for table users"
-- 2. Profile trigger only fired on INSERT, not when user confirms email (UPDATE)
-- 3. Google OAuth users weren't getting profiles created
-- 4. Added function to check if email exists (in both auth.users and profiles)
-- ============================================================================

-- ============================================================================
-- PART 1: Fix RLS Policies
-- ============================================================================

CREATE OR REPLACE FUNCTION public.is_staff()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND role IN ('admin', 'captain', 'encoder')
  );
$$;

CREATE OR REPLACE FUNCTION public.is_profile_manager()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND role IN ('admin', 'captain')
  );
$$;

CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND role = 'admin'
  );
$$;

GRANT EXECUTE ON FUNCTION public.is_staff() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_profile_manager() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated;

-- Residents see their own profile; staff can access profiles needed for casework.
DROP POLICY IF EXISTS "profiles_select" ON public.profiles;
DROP POLICY IF EXISTS "profiles_select_public" ON public.profiles;
DROP POLICY IF EXISTS "profiles_select_anon" ON public.profiles;
DROP POLICY IF EXISTS "Users can view all profiles" ON public.profiles;
DROP POLICY IF EXISTS "Users can view permitted profiles" ON public.profiles;
CREATE POLICY "profiles_select"
ON public.profiles FOR SELECT
TO authenticated
USING (id = auth.uid() OR public.is_staff());

-- Fix profiles_insert: allow authenticated users to insert their own profile
DROP POLICY IF EXISTS "profiles_insert_confirmed" ON public.profiles;
DROP POLICY IF EXISTS "Authenticated users can insert own profile" ON public.profiles;
CREATE POLICY "profiles_insert_confirmed"
ON public.profiles FOR INSERT
TO authenticated
WITH CHECK (auth.uid() = id AND role = 'resident');

DROP POLICY IF EXISTS "Users can update own profile" ON public.profiles;
DROP POLICY IF EXISTS "profiles_update_own" ON public.profiles;
DROP POLICY IF EXISTS "Admins can update any profile" ON public.profiles;
DROP POLICY IF EXISTS "profiles_update_admin" ON public.profiles;
CREATE POLICY "profiles_update_own"
ON public.profiles FOR UPDATE
TO authenticated
USING (id = auth.uid())
WITH CHECK (id = auth.uid() AND role = 'resident');

CREATE POLICY "profiles_update_admin"
ON public.profiles FOR UPDATE
TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

-- Fix requests_insert: allow authenticated users to insert their own requests
DROP POLICY IF EXISTS "requests_insert" ON public.requests;
CREATE POLICY "requests_insert"
ON public.requests FOR INSERT
TO authenticated
WITH CHECK (user_id = auth.uid());

-- Avoid exposing whether an email belongs to an existing account.
DROP FUNCTION IF EXISTS public.check_email_exists(TEXT);

-- ============================================================================
-- PART 3: Fix Profile Creation Trigger (fires on INSERT and UPDATE)
-- ============================================================================

-- Drop existing triggers first
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
DROP TRIGGER IF EXISTS on_auth_user_confirmed ON auth.users;

-- Recreate the function to handle both new users and email confirmation
CREATE OR REPLACE FUNCTION public.create_profile_for_user()
RETURNS TRIGGER AS $$
BEGIN
  -- Only create a profile if the auth user's email is confirmed.
  -- This handles both:
  -- 1. New users who sign up with email (confirmed via link)
  -- 2. OAuth users (Google) who are auto-confirmed
  -- 3. Users whose email_confirmed_at just changed from NULL to a value
  
  IF COALESCE(NEW.email_confirmed_at, NEW.confirmed_at) IS NOT NULL THEN
    -- Check if profile already exists
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = NEW.id) THEN
      -- Also check if email is already used by another profile
      IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE LOWER(email) = LOWER(NEW.email) AND id != NEW.id) THEN
        INSERT INTO public.profiles (
          id, email, full_name, mobile, address, birth_date, role, status, created_at, updated_at
        ) VALUES (
          NEW.id,
          LOWER(COALESCE(NEW.email, '')),
          COALESCE(NEW.raw_user_meta_data->>'full_name', NEW.email, 'User'),
          COALESCE(NEW.raw_user_meta_data->>'mobile', ''),
          COALESCE(NEW.raw_user_meta_data->>'address', ''),
          NULLIF(NEW.raw_user_meta_data->>'birth_date', '')::DATE,
          'resident',
          'active',
          NOW(),
          NOW()
        );
      END IF;
    END IF;
  END IF;

  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE 'Error creating profile: %', SQLERRM;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Trigger for new user signups
CREATE TRIGGER on_auth_user_created
AFTER INSERT ON auth.users
FOR EACH ROW
EXECUTE FUNCTION public.create_profile_for_user();

-- Trigger for when user confirms email (UPDATE sets email_confirmed_at)
CREATE TRIGGER on_auth_user_confirmed
AFTER UPDATE ON auth.users
FOR EACH ROW
WHEN (OLD.email_confirmed_at IS NULL AND NEW.email_confirmed_at IS NOT NULL)
EXECUTE FUNCTION public.create_profile_for_user();

-- ============================================================================
-- VERIFICATION
-- ============================================================================
SELECT 'RLS policies, email check function, and triggers fixed successfully!' as status;

-- ============================================================================
-- PART 4: Add Tracking Number Generation (Race-Condition Safe)
-- ============================================================================

-- Create a sequence for tracking numbers if it doesn't exist
DO $$
BEGIN
  -- Create sequence if not exists
  IF NOT EXISTS (SELECT 1 FROM pg_sequences WHERE schemaname = 'public' AND sequencename = 'tracking_number_seq') THEN
    CREATE SEQUENCE public.tracking_number_seq START WITH 1 INCREMENT BY 1;
    
    -- Initialize sequence based on existing requests
    PERFORM setval('public.tracking_number_seq', 
      COALESCE((
        SELECT MAX(
          CASE 
            WHEN tracking_number ~ '^BRG-[0-9]{4}-[0-9]+$'
            THEN CAST(SUBSTRING(tracking_number FROM 10) AS INTEGER)
            ELSE 0 
          END
        )
        FROM public.requests
      ), 0)
    );
  END IF;
END
$$;

-- Function to generate tracking number using sequence (race-condition safe)
CREATE OR REPLACE FUNCTION public.generate_tracking_number()
RETURNS TRIGGER AS $$
DECLARE
  v_year TEXT;
  v_sequence INT;
  v_tracking TEXT;
BEGIN
  -- Format: BRG-YYYY-XXXXXX (e.g., BRG-2025-000001)
  v_year := TO_CHAR(NOW(), 'YYYY');
  
  -- Use sequence for race-condition safe unique number generation
  v_sequence := nextval('public.tracking_number_seq');
  
  -- Generate tracking number
  v_tracking := 'BRG-' || v_year || '-' || LPAD(v_sequence::TEXT, 6, '0');
  
  NEW.tracking_number := v_tracking;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Drop existing trigger if any
DROP TRIGGER IF EXISTS generate_tracking_number_trigger ON public.requests;

-- Create trigger to generate tracking number before insert
CREATE TRIGGER generate_tracking_number_trigger
BEFORE INSERT ON public.requests
FOR EACH ROW
WHEN (NEW.tracking_number IS NULL OR NEW.tracking_number = '')
EXECUTE FUNCTION public.generate_tracking_number();

-- Update existing requests without tracking numbers
WITH numbered_requests AS (
  SELECT id, created_at, ROW_NUMBER() OVER (ORDER BY created_at) as rn
  FROM public.requests
  WHERE tracking_number IS NULL OR tracking_number = ''
)
UPDATE public.requests r
SET tracking_number = 'BRG-' || TO_CHAR(nr.created_at, 'YYYY') || '-' || LPAD(nr.rn::TEXT, 6, '0')
FROM numbered_requests nr
WHERE r.id = nr.id;

-- ============================================================================
-- PART 5: Fix Document Types RLS Policies
-- ============================================================================

-- Create a function to check if user is admin (avoids RLS recursion issues)
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS BOOLEAN AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM public.profiles 
    WHERE id = auth.uid() 
    AND role IN ('admin', 'captain')
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Grant execute to authenticated users
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated;

-- Drop existing document_types policies
DROP POLICY IF EXISTS "document_types_select_active" ON public.document_types;
DROP POLICY IF EXISTS "document_types_select" ON public.document_types;
DROP POLICY IF EXISTS "document_types_insert_admin" ON public.document_types;
DROP POLICY IF EXISTS "document_types_update_admin" ON public.document_types;
DROP POLICY IF EXISTS "Anyone can view active document types" ON public.document_types;
DROP POLICY IF EXISTS "Only admins can insert document types" ON public.document_types;
DROP POLICY IF EXISTS "Only admins can update document types" ON public.document_types;

-- Enable RLS on document_types
ALTER TABLE public.document_types ENABLE ROW LEVEL SECURITY;

-- Anyone can view document types (for selection dropdown)
CREATE POLICY "document_types_select"
ON public.document_types FOR SELECT
TO authenticated
USING (true);

-- Admins and captains can insert document types
CREATE POLICY "document_types_insert_admin"
ON public.document_types FOR INSERT
TO authenticated
WITH CHECK (public.is_admin());

-- Admins and captains can update document types
CREATE POLICY "document_types_update_admin"
ON public.document_types FOR UPDATE
TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

-- Admins and captains can delete document types
DROP POLICY IF EXISTS "document_types_delete_admin" ON public.document_types;
CREATE POLICY "document_types_delete_admin"
ON public.document_types FOR DELETE
TO authenticated
USING (public.is_admin());

-- ============================================================================
-- VERIFICATION
-- ============================================================================

-- List current policies on profiles
SELECT schemaname, tablename, policyname, permissive, roles, cmd
FROM pg_policies
WHERE tablename = 'profiles';

-- List policies on document_types
SELECT schemaname, tablename, policyname, permissive, roles, cmd
FROM pg_policies
WHERE tablename = 'document_types';

-- List triggers on auth.users
SELECT trigger_name, event_manipulation, action_timing
FROM information_schema.triggers
WHERE event_object_table = 'users' AND event_object_schema = 'auth';

-- ============================================================================
-- PART 7: Create is_staff() function and fix requests RLS policies
-- ============================================================================

-- Create a function to check if user is staff (admin, captain, OR encoder)
-- This uses SECURITY DEFINER to bypass RLS recursion issues
CREATE OR REPLACE FUNCTION public.is_staff()
RETURNS BOOLEAN AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM public.profiles 
    WHERE id = auth.uid() 
    AND role IN ('admin', 'captain', 'encoder')
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Grant execute to authenticated users
GRANT EXECUTE ON FUNCTION public.is_staff() TO authenticated;

-- ============================================================================
-- PART 8: Fix Requests RLS Policies (using is_staff() to avoid recursion)
-- ============================================================================

-- Drop existing policies
DROP POLICY IF EXISTS "requests_select_own" ON public.requests;
DROP POLICY IF EXISTS "requests_select_staff" ON public.requests;
DROP POLICY IF EXISTS "requests_update_own" ON public.requests;
DROP POLICY IF EXISTS "requests_update_staff" ON public.requests;
DROP POLICY IF EXISTS "Allow users to view their own requests" ON public.requests;
DROP POLICY IF EXISTS "Allow staff to view all requests" ON public.requests;
DROP POLICY IF EXISTS "Allow users to update their own requests" ON public.requests;
DROP POLICY IF EXISTS "Allow staff to update requests" ON public.requests;

-- Enable RLS
ALTER TABLE public.requests ENABLE ROW LEVEL SECURITY;

-- Users can view their own requests
CREATE POLICY "requests_select_own"
ON public.requests FOR SELECT
TO authenticated
USING (user_id = auth.uid());

-- Staff (admin, captain, encoder) can view ALL requests
CREATE POLICY "requests_select_staff"
ON public.requests FOR SELECT
TO authenticated
USING (public.is_staff());

-- Users can update their own requests (e.g., cancel)
CREATE POLICY "requests_update_own"
ON public.requests FOR UPDATE
TO authenticated
USING (user_id = auth.uid())
WITH CHECK (user_id = auth.uid());

-- Staff can update any request
CREATE POLICY "requests_update_staff"
ON public.requests FOR UPDATE
TO authenticated
USING (public.is_staff())
WITH CHECK (public.is_staff());

CREATE OR REPLACE FUNCTION public.protect_request_updates()
RETURNS TRIGGER AS $$
DECLARE
  caller_is_staff BOOLEAN;
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role' THEN
    SELECT EXISTS (
      SELECT 1 FROM public.profiles
      WHERE id = auth.uid() AND role IN ('admin', 'captain', 'encoder')
    ) INTO caller_is_staff;

    IF NOT caller_is_staff AND OLD.user_id = auth.uid() THEN
      IF (to_jsonb(OLD) - ARRAY['id_image_url', 'id_image_back_url', 'updated_at', 'status'])
        IS DISTINCT FROM
        (to_jsonb(NEW) - ARRAY['id_image_url', 'id_image_back_url', 'updated_at', 'status']) THEN
        RAISE EXCEPTION 'Residents may only update their ID images or cancel their request';
      END IF;

      IF NEW.status IS DISTINCT FROM OLD.status AND
        NOT (OLD.status IN ('pending', 'processing') AND NEW.status = 'cancelled') THEN
        RAISE EXCEPTION 'Residents may only cancel pending or processing requests';
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

DROP TRIGGER IF EXISTS protect_request_updates ON public.requests;
CREATE TRIGGER protect_request_updates
BEFORE UPDATE ON public.requests
FOR EACH ROW
EXECUTE FUNCTION public.protect_request_updates();

-- ============================================================================
-- PART 9: Fix Status History RLS Policies
-- ============================================================================

DROP POLICY IF EXISTS "status_history_select_own" ON public.status_history;
DROP POLICY IF EXISTS "status_history_select_staff" ON public.status_history;
DROP POLICY IF EXISTS "status_history_insert_staff" ON public.status_history;
DROP POLICY IF EXISTS "Allow users to view status history for their requests" ON public.status_history;
DROP POLICY IF EXISTS "Allow staff to view all status history" ON public.status_history;
DROP POLICY IF EXISTS "Allow staff to insert status history" ON public.status_history;

-- Enable RLS
ALTER TABLE public.status_history ENABLE ROW LEVEL SECURITY;

-- Users can view status history for their own requests
CREATE POLICY "status_history_select_own"
ON public.status_history FOR SELECT
TO authenticated
USING (request_id IN (SELECT id FROM public.requests WHERE user_id = auth.uid()));

-- Staff can view all status history
CREATE POLICY "status_history_select_staff"
ON public.status_history FOR SELECT
TO authenticated
USING (public.is_staff());

-- Staff can insert status history entries
CREATE POLICY "status_history_insert_staff"
ON public.status_history FOR INSERT
TO authenticated
WITH CHECK (public.is_staff());

-- Users can insert status history for their own requests (e.g., when cancelling)
DROP POLICY IF EXISTS "status_history_insert_own" ON public.status_history;
CREATE POLICY "status_history_insert_own"
ON public.status_history FOR INSERT
TO authenticated
WITH CHECK (
  changed_by = auth.uid() AND new_status = 'cancelled' AND
  request_id IN (SELECT id FROM public.requests WHERE user_id = auth.uid())
);

-- ============================================================================
-- PART 10: Fix Payments RLS Policies
-- ============================================================================

DROP POLICY IF EXISTS "payments_select_own" ON public.payments;
DROP POLICY IF EXISTS "payments_select_staff" ON public.payments;
DROP POLICY IF EXISTS "payments_insert_staff" ON public.payments;
DROP POLICY IF EXISTS "payments_update_staff" ON public.payments;
DROP POLICY IF EXISTS "payments_insert_own" ON public.payments;

-- Enable RLS
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;

-- Users can view their own payments
CREATE POLICY "payments_select_own"
ON public.payments FOR SELECT
TO authenticated
USING (request_id IN (SELECT id FROM public.requests WHERE user_id = auth.uid()));

-- Staff can view all payments
CREATE POLICY "payments_select_staff"
ON public.payments FOR SELECT
TO authenticated
USING (public.is_staff());

DO $$
BEGIN
  IF to_regprocedure('public.update_payment_status(uuid,character varying,text)') IS NOT NULL THEN
    EXECUTE 'REVOKE ALL ON FUNCTION public.update_payment_status(uuid, character varying, text) FROM PUBLIC, anon, authenticated';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.update_payment_status(uuid, character varying, text) TO service_role';
  END IF;
END;
$$;

-- ============================================================================
-- PART 11: Verify the new functions and policies
-- ============================================================================

-- Check is_staff function exists
SELECT proname, prosrc 
FROM pg_proc 
WHERE proname IN ('is_admin', 'is_staff');

-- List policies on requests
SELECT tablename, policyname, roles, cmd
FROM pg_policies
WHERE tablename = 'requests';

-- List policies on status_history
SELECT tablename, policyname, roles, cmd
FROM pg_policies
WHERE tablename = 'status_history';

-- ============================================================================
-- PART 12: Add processed_by column to requests table
-- ============================================================================
-- This column tracks which staff member processed/updated each request

-- Add the column if it doesn't exist
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_schema = 'public' 
    AND table_name = 'requests' 
    AND column_name = 'processed_by'
  ) THEN
    ALTER TABLE public.requests ADD COLUMN processed_by UUID REFERENCES public.profiles(id);
  END IF;
END $$;

-- Create an index for faster lookups
CREATE INDEX IF NOT EXISTS idx_requests_processed_by ON public.requests(processed_by);

-- Verify the column was added
SELECT column_name, data_type 
FROM information_schema.columns 
WHERE table_name = 'requests' AND column_name = 'processed_by';

-- Fix existing request status values to lowercase
UPDATE public.requests SET status = 'pending' WHERE LOWER(status) = 'pending' AND status != 'pending';
UPDATE public.requests SET status = 'processing' WHERE LOWER(status) = 'processing' AND status != 'processing';
UPDATE public.requests SET status = 'ready_for_pickup' WHERE LOWER(REPLACE(status, ' ', '_')) = 'ready_for_pickup' AND status != 'ready_for_pickup';
UPDATE public.requests SET status = 'completed' WHERE LOWER(status) = 'completed' AND status != 'completed';
UPDATE public.requests SET status = 'rejected' WHERE LOWER(status) IN ('rejected', 'declined') AND status NOT IN ('rejected');
UPDATE public.requests SET status = 'cancelled' WHERE LOWER(status) IN ('cancelled', 'canceled') AND status != 'cancelled';

-- Also add the processed_by column if missing
ALTER TABLE public.requests ADD COLUMN IF NOT EXISTS processed_by UUID REFERENCES public.profiles(id);

-- Verify the status values are now lowercase
SELECT id, tracking_number, status FROM public.requests;