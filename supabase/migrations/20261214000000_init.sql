-- ============================================================================
-- BARANGAY SYSTEM - CANONICAL INITIAL SCHEMA
-- ============================================================================
-- This is the single source of truth for a fresh Supabase project.
-- It consolidates the former supabase/sql/*.sql scripts, which were a set of
-- overlapping one-off fixes. Do not apply those old scripts; they are kept
-- under supabase/legacy/ for historical reference only.
--
-- Covers the contracts used by src/ and supabase/functions/:
--   * roles: resident, encoder, captain, admin
--   * request lifecycle: pending -> processing -> ready_for_pickup ->
--     completed, plus rejected and cancelled
--   * resident cancellation while pending/processing
--   * tracking numbers generated race-safely from a sequence
--   * ID uploads (front/back) and additional/signed documents
--   * payment columns and the payments table (online payments are currently
--     disabled in the UI, but the schema is ready for them)
--
-- Safe to apply to a new, empty project. Most statements are idempotent so a
-- failed partial run can be retried.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Extensions
-- ----------------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- ----------------------------------------------------------------------------
-- 2. Tables
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  email TEXT UNIQUE NOT NULL,
  full_name TEXT NOT NULL,
  address TEXT,
  mobile TEXT,
  birth_date DATE,
  gender VARCHAR(20),
  civil_status VARCHAR(50),
  role VARCHAR(50) NOT NULL DEFAULT 'resident'
    CHECK (role IN ('resident', 'encoder', 'captain', 'admin')),
  status VARCHAR(50) NOT NULL DEFAULT 'active'
    CHECK (status IN ('active', 'inactive', 'suspended')),
  avatar_url TEXT,
  metadata JSONB NOT NULL DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW()),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW()),
  last_login TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_profiles_email ON public.profiles(email);
CREATE INDEX IF NOT EXISTS idx_profiles_role ON public.profiles(role);
CREATE INDEX IF NOT EXISTS idx_profiles_status ON public.profiles(status);
CREATE INDEX IF NOT EXISTS idx_profiles_created_at ON public.profiles(created_at DESC);

CREATE TABLE IF NOT EXISTS public.document_types (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  name VARCHAR(255) NOT NULL UNIQUE,
  description TEXT,
  price DECIMAL(10, 2) NOT NULL DEFAULT 0 CHECK (price >= 0),
  processing_days INTEGER NOT NULL DEFAULT 1 CHECK (processing_days > 0),
  requirements TEXT[] NOT NULL DEFAULT '{}',
  is_active BOOLEAN NOT NULL DEFAULT true,
  category VARCHAR(100),
  icon TEXT,
  metadata JSONB NOT NULL DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW()),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW()),
  created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL
);

CREATE INDEX IF NOT EXISTS idx_document_types_is_active ON public.document_types(is_active);
CREATE INDEX IF NOT EXISTS idx_document_types_category ON public.document_types(category);

CREATE TABLE IF NOT EXISTS public.requests (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  document_type_id UUID NOT NULL REFERENCES public.document_types(id) ON DELETE RESTRICT,
  tracking_number VARCHAR(100) UNIQUE,
  status VARCHAR(50) NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'processing', 'ready_for_pickup', 'completed', 'rejected', 'cancelled')),
  quantity INTEGER NOT NULL DEFAULT 1 CHECK (quantity > 0),
  purpose TEXT,
  priority VARCHAR(50) NOT NULL DEFAULT 'normal'
    CHECK (priority IN ('low', 'normal', 'high', 'urgent')),
  -- Payment state. The app currently collects fees in person; these columns
  -- are kept so online payments can be re-enabled without a migration.
  payment_status VARCHAR(50) NOT NULL DEFAULT 'unpaid'
    CHECK (payment_status IN ('unpaid', 'pending', 'processing', 'paid', 'completed', 'failed', 'refunded')),
  stripe_payment_intent_id VARCHAR(255) UNIQUE,
  payment_reference VARCHAR(255),
  payment_method VARCHAR(50),
  payment_date TIMESTAMPTZ,
  payment_receipt_url TEXT,
  amount_paid DECIMAL(10, 2) NOT NULL DEFAULT 0 CHECK (amount_paid >= 0),
  pickup_date DATE,
  estimated_completion_date DATE,
  admin_notes TEXT,
  processed_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  id_image_url TEXT,
  id_image_back_url TEXT,
  signed_document_url TEXT,
  metadata JSONB NOT NULL DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW()),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW()),
  completed_at TIMESTAMPTZ,
  assigned_to UUID REFERENCES public.profiles(id) ON DELETE SET NULL
);

CREATE INDEX IF NOT EXISTS idx_requests_user_id ON public.requests(user_id);
CREATE INDEX IF NOT EXISTS idx_requests_status ON public.requests(status);
CREATE INDEX IF NOT EXISTS idx_requests_created_at ON public.requests(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_requests_document_type_id ON public.requests(document_type_id);
CREATE INDEX IF NOT EXISTS idx_requests_assigned_to ON public.requests(assigned_to);
CREATE INDEX IF NOT EXISTS idx_requests_processed_by ON public.requests(processed_by);
CREATE INDEX IF NOT EXISTS idx_requests_payment_status ON public.requests(payment_status);
CREATE INDEX IF NOT EXISTS idx_requests_tracking_number ON public.requests(tracking_number);

CREATE SEQUENCE IF NOT EXISTS public.tracking_number_seq START WITH 1 INCREMENT BY 1;

CREATE TABLE IF NOT EXISTS public.status_history (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  request_id UUID NOT NULL REFERENCES public.requests(id) ON DELETE CASCADE,
  old_status VARCHAR(50),
  new_status VARCHAR(50) NOT NULL,
  changed_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  reason TEXT,
  notes TEXT,
  metadata JSONB NOT NULL DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW())
);

CREATE INDEX IF NOT EXISTS idx_status_history_request_id ON public.status_history(request_id);
CREATE INDEX IF NOT EXISTS idx_status_history_changed_by ON public.status_history(changed_by);
CREATE INDEX IF NOT EXISTS idx_status_history_created_at ON public.status_history(created_at DESC);

CREATE TABLE IF NOT EXISTS public.payments (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  request_id UUID NOT NULL REFERENCES public.requests(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  stripe_payment_intent_id VARCHAR(255) UNIQUE,
  stripe_charge_id VARCHAR(255),
  amount_php DECIMAL(10, 2) NOT NULL CHECK (amount_php >= 0),
  currency VARCHAR(3) NOT NULL DEFAULT 'PHP',
  payment_method VARCHAR(50) NOT NULL
    CHECK (payment_method IN ('card', 'gcash', 'maya', 'bank_transfer', 'cash', 'paypal', 'other')),
  payment_status VARCHAR(50) NOT NULL DEFAULT 'pending'
    CHECK (payment_status IN ('pending', 'processing', 'completed', 'succeeded', 'failed', 'cancelled', 'refunded')),
  payment_date TIMESTAMPTZ,
  transaction_id VARCHAR(255) UNIQUE,
  description TEXT,
  receipt_url TEXT,
  receipt_email VARCHAR(255),
  metadata JSONB NOT NULL DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW()),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW()),
  completed_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_payments_request_id ON public.payments(request_id);
CREATE INDEX IF NOT EXISTS idx_payments_user_id ON public.payments(user_id);
CREATE INDEX IF NOT EXISTS idx_payments_status ON public.payments(payment_status);
CREATE INDEX IF NOT EXISTS idx_payments_created_at ON public.payments(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_payments_stripe_payment_intent_id ON public.payments(stripe_payment_intent_id);

CREATE TABLE IF NOT EXISTS public.resident_documents (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  request_id UUID NOT NULL REFERENCES public.requests(id) ON DELETE CASCADE,
  file_name VARCHAR(255) NOT NULL,
  file_size INTEGER,
  file_type VARCHAR(100),
  file_path TEXT NOT NULL,
  storage_bucket VARCHAR(100) NOT NULL DEFAULT 'signed-documents',
  document_category VARCHAR(50)
    CHECK (document_category IN ('additional-document', 'signed-document', 'other')),
  uploaded_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  is_public BOOLEAN NOT NULL DEFAULT false,
  metadata JSONB NOT NULL DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW()),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW())
);

CREATE INDEX IF NOT EXISTS idx_resident_documents_request_id ON public.resident_documents(request_id);
CREATE INDEX IF NOT EXISTS idx_resident_documents_document_category ON public.resident_documents(document_category);
CREATE INDEX IF NOT EXISTS idx_resident_documents_uploaded_by ON public.resident_documents(uploaded_by);
CREATE INDEX IF NOT EXISTS idx_resident_documents_created_at ON public.resident_documents(created_at DESC);

CREATE TABLE IF NOT EXISTS public.notifications (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  request_id UUID REFERENCES public.requests(id) ON DELETE SET NULL,
  type VARCHAR(50) NOT NULL
    CHECK (type IN ('request_created', 'status_updated', 'payment_received', 'ready_for_pickup', 'request_rejected', 'message', 'other')),
  title VARCHAR(255) NOT NULL,
  message TEXT NOT NULL,
  is_read BOOLEAN NOT NULL DEFAULT false,
  read_at TIMESTAMPTZ,
  action_url TEXT,
  metadata JSONB NOT NULL DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW())
);

CREATE INDEX IF NOT EXISTS idx_notifications_user_id ON public.notifications(user_id);
CREATE INDEX IF NOT EXISTS idx_notifications_is_read ON public.notifications(is_read);
CREATE INDEX IF NOT EXISTS idx_notifications_created_at ON public.notifications(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_notifications_request_id ON public.notifications(request_id);

CREATE TABLE IF NOT EXISTS public.audit_logs (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  action VARCHAR(100) NOT NULL,
  table_name VARCHAR(50),
  record_id UUID,
  old_values JSONB,
  new_values JSONB,
  ip_address INET,
  user_agent TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW())
);

CREATE INDEX IF NOT EXISTS idx_audit_logs_user_id ON public.audit_logs(user_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_action ON public.audit_logs(action);
CREATE INDEX IF NOT EXISTS idx_audit_logs_created_at ON public.audit_logs(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_record_id ON public.audit_logs(record_id);

CREATE TABLE IF NOT EXISTS public.settings (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  key VARCHAR(255) UNIQUE NOT NULL,
  value JSONB,
  description TEXT,
  is_public BOOLEAN NOT NULL DEFAULT false,
  category VARCHAR(50),
  created_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW()),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT TIMEZONE('utc', NOW())
);

-- ----------------------------------------------------------------------------
-- 3. Helper functions
-- ----------------------------------------------------------------------------
-- These are SECURITY DEFINER so RLS policies can read profiles without
-- recursively re-triggering the profiles policies.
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

CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

-- Generate a race-safe tracking number, e.g. BRG-2026-000001.
CREATE OR REPLACE FUNCTION public.generate_tracking_number()
RETURNS TRIGGER AS $$
DECLARE
  v_sequence BIGINT;
BEGIN
  IF NEW.tracking_number IS NULL OR NEW.tracking_number = '' THEN
    v_sequence := nextval('public.tracking_number_seq');
    NEW.tracking_number := 'BRG-' || TO_CHAR(NOW(), 'YYYY') || '-' || LPAD(v_sequence::TEXT, 6, '0');
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

-- Residents may only touch their ID images or cancel pending/processing work.
-- Staff (and service role) may update anything.
CREATE OR REPLACE FUNCTION public.protect_request_updates()
RETURNS TRIGGER AS $$
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role' AND NOT public.is_staff() THEN
    IF OLD.user_id <> auth.uid() THEN
      RAISE EXCEPTION 'You may only update your own requests';
    END IF;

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

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Log every status change. Resident cancellations are recorded by the app
-- itself, so skip them here to avoid duplicate timeline entries.
CREATE OR REPLACE FUNCTION public.log_request_status_change()
RETURNS TRIGGER AS $$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status
    AND NOT (NEW.status = 'cancelled' AND auth.uid() = OLD.user_id) THEN
    INSERT INTO public.status_history (request_id, old_status, new_status, changed_by, reason)
    VALUES (NEW.id, OLD.status, NEW.status, auth.uid(), 'Status updated');
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

CREATE OR REPLACE FUNCTION public.log_request_created()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO public.status_history (request_id, old_status, new_status, changed_by, notes)
  VALUES (NEW.id, NULL, NEW.status, NEW.user_id, 'Request submitted');
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Create the profile only after the email is confirmed. This matches the
-- client flow (signUpResident intentionally does not insert a profile) and
-- also covers Google OAuth users, which are confirmed at signup.
CREATE OR REPLACE FUNCTION public.create_profile_for_user()
RETURNS TRIGGER AS $$
BEGIN
  IF COALESCE(NEW.email_confirmed_at, NEW.confirmed_at) IS NULL THEN
    RETURN NEW;
  END IF;

  IF EXISTS (SELECT 1 FROM public.profiles WHERE id = NEW.id) THEN
    RETURN NEW;
  END IF;

  BEGIN
    INSERT INTO public.profiles (id, email, full_name, address, mobile, birth_date, role)
    VALUES (
      NEW.id,
      LOWER(NEW.email),
      COALESCE(NULLIF(NEW.raw_user_meta_data->>'full_name', ''), split_part(NEW.email, '@', 1), 'Resident'),
      COALESCE(NEW.raw_user_meta_data->>'address', ''),
      COALESCE(NEW.raw_user_meta_data->>'mobile', ''),
      NULLIF(NEW.raw_user_meta_data->>'birth_date', '')::DATE,
      'resident'
    );
  EXCEPTION WHEN unique_violation THEN
    -- Another profile already owns this email; leave the account without a
    -- profile so the app can surface a clear error.
    NULL;
  END;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- ----------------------------------------------------------------------------
-- 4. Triggers
-- ----------------------------------------------------------------------------
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
AFTER INSERT ON auth.users
FOR EACH ROW
EXECUTE FUNCTION public.create_profile_for_user();

DROP TRIGGER IF EXISTS on_auth_user_confirmed ON auth.users;
CREATE TRIGGER on_auth_user_confirmed
AFTER UPDATE ON auth.users
FOR EACH ROW
WHEN (OLD.email_confirmed_at IS NULL AND NEW.email_confirmed_at IS NOT NULL)
EXECUTE FUNCTION public.create_profile_for_user();

DROP TRIGGER IF EXISTS generate_tracking_number_trigger ON public.requests;
CREATE TRIGGER generate_tracking_number_trigger
BEFORE INSERT ON public.requests
FOR EACH ROW
EXECUTE FUNCTION public.generate_tracking_number();

DROP TRIGGER IF EXISTS protect_request_updates ON public.requests;
CREATE TRIGGER protect_request_updates
BEFORE UPDATE ON public.requests
FOR EACH ROW
EXECUTE FUNCTION public.protect_request_updates();

DROP TRIGGER IF EXISTS log_request_status_change ON public.requests;
CREATE TRIGGER log_request_status_change
AFTER UPDATE ON public.requests
FOR EACH ROW
EXECUTE FUNCTION public.log_request_status_change();

DROP TRIGGER IF EXISTS log_request_created ON public.requests;
CREATE TRIGGER log_request_created
AFTER INSERT ON public.requests
FOR EACH ROW
EXECUTE FUNCTION public.log_request_created();

DROP TRIGGER IF EXISTS update_profiles_updated_at ON public.profiles;
CREATE TRIGGER update_profiles_updated_at
BEFORE UPDATE ON public.profiles
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS update_document_types_updated_at ON public.document_types;
CREATE TRIGGER update_document_types_updated_at
BEFORE UPDATE ON public.document_types
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS update_requests_updated_at ON public.requests;
CREATE TRIGGER update_requests_updated_at
BEFORE UPDATE ON public.requests
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS update_payments_updated_at ON public.payments;
CREATE TRIGGER update_payments_updated_at
BEFORE UPDATE ON public.payments
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS update_resident_documents_updated_at ON public.resident_documents;
CREATE TRIGGER update_resident_documents_updated_at
BEFORE UPDATE ON public.resident_documents
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS update_settings_updated_at ON public.settings;
CREATE TRIGGER update_settings_updated_at
BEFORE UPDATE ON public.settings
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

-- ----------------------------------------------------------------------------
-- 5. Row Level Security
-- ----------------------------------------------------------------------------
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.document_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.resident_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.settings ENABLE ROW LEVEL SECURITY;

-- Profiles: read own or (as staff) everyone; update own without changing role.
DROP POLICY IF EXISTS "profiles_select_permitted" ON public.profiles;
CREATE POLICY "profiles_select_permitted"
ON public.profiles FOR SELECT
TO authenticated
USING (auth.uid() = id OR public.is_staff());

DROP POLICY IF EXISTS "profiles_insert_own" ON public.profiles;
CREATE POLICY "profiles_insert_own"
ON public.profiles FOR INSERT
TO authenticated
WITH CHECK (auth.uid() = id AND role = 'resident');

DROP POLICY IF EXISTS "profiles_update_own" ON public.profiles;
CREATE POLICY "profiles_update_own"
ON public.profiles FOR UPDATE
TO authenticated
USING (auth.uid() = id)
WITH CHECK (auth.uid() = id AND role = 'resident');

DROP POLICY IF EXISTS "profiles_update_admin" ON public.profiles;
CREATE POLICY "profiles_update_admin"
ON public.profiles FOR UPDATE
TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

-- Document types: everyone sees active ones, staff sees all; managers edit.
DROP POLICY IF EXISTS "document_types_select" ON public.document_types;
CREATE POLICY "document_types_select"
ON public.document_types FOR SELECT
TO authenticated
USING (is_active = true OR public.is_staff());

DROP POLICY IF EXISTS "document_types_insert" ON public.document_types;
CREATE POLICY "document_types_insert"
ON public.document_types FOR INSERT
TO authenticated
WITH CHECK (public.is_profile_manager());

DROP POLICY IF EXISTS "document_types_update" ON public.document_types;
CREATE POLICY "document_types_update"
ON public.document_types FOR UPDATE
TO authenticated
USING (public.is_profile_manager())
WITH CHECK (public.is_profile_manager());

DROP POLICY IF EXISTS "document_types_delete" ON public.document_types;
CREATE POLICY "document_types_delete"
ON public.document_types FOR DELETE
TO authenticated
USING (public.is_profile_manager());

-- Requests: residents see/own their requests, staff sees all.
DROP POLICY IF EXISTS "requests_select_own" ON public.requests;
CREATE POLICY "requests_select_own"
ON public.requests FOR SELECT
TO authenticated
USING (user_id = auth.uid());

DROP POLICY IF EXISTS "requests_select_staff" ON public.requests;
CREATE POLICY "requests_select_staff"
ON public.requests FOR SELECT
TO authenticated
USING (public.is_staff());

DROP POLICY IF EXISTS "requests_insert_own" ON public.requests;
CREATE POLICY "requests_insert_own"
ON public.requests FOR INSERT
TO authenticated
WITH CHECK (
  user_id = auth.uid()
  AND EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'resident')
);

DROP POLICY IF EXISTS "requests_update_own" ON public.requests;
CREATE POLICY "requests_update_own"
ON public.requests FOR UPDATE
TO authenticated
USING (user_id = auth.uid())
WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS "requests_update_staff" ON public.requests;
CREATE POLICY "requests_update_staff"
ON public.requests FOR UPDATE
TO authenticated
USING (public.is_staff())
WITH CHECK (public.is_staff());

-- Status history: owner sees their timeline, staff sees everything.
DROP POLICY IF EXISTS "status_history_select_own" ON public.status_history;
CREATE POLICY "status_history_select_own"
ON public.status_history FOR SELECT
TO authenticated
USING (request_id IN (SELECT id FROM public.requests WHERE user_id = auth.uid()));

DROP POLICY IF EXISTS "status_history_select_staff" ON public.status_history;
CREATE POLICY "status_history_select_staff"
ON public.status_history FOR SELECT
TO authenticated
USING (public.is_staff());

DROP POLICY IF EXISTS "status_history_insert_own" ON public.status_history;
CREATE POLICY "status_history_insert_own"
ON public.status_history FOR INSERT
TO authenticated
WITH CHECK (
  public.is_staff()
  OR request_id IN (SELECT id FROM public.requests WHERE user_id = auth.uid())
);

-- Payments: read own, staff reads all. Writes happen via service role.
DROP POLICY IF EXISTS "payments_select_own" ON public.payments;
CREATE POLICY "payments_select_own"
ON public.payments FOR SELECT
TO authenticated
USING (user_id = auth.uid());

DROP POLICY IF EXISTS "payments_select_staff" ON public.payments;
CREATE POLICY "payments_select_staff"
ON public.payments FOR SELECT
TO authenticated
USING (public.is_staff());

-- Resident documents: owner/staff can read and delete; uploader inserts.
DROP POLICY IF EXISTS "resident_documents_select" ON public.resident_documents;
CREATE POLICY "resident_documents_select"
ON public.resident_documents FOR SELECT
TO authenticated
USING (
  uploaded_by = auth.uid()
  OR request_id IN (SELECT id FROM public.requests WHERE user_id = auth.uid())
  OR public.is_staff()
);

DROP POLICY IF EXISTS "resident_documents_insert" ON public.resident_documents;
CREATE POLICY "resident_documents_insert"
ON public.resident_documents FOR INSERT
TO authenticated
WITH CHECK (uploaded_by = auth.uid());

DROP POLICY IF EXISTS "resident_documents_delete" ON public.resident_documents;
CREATE POLICY "resident_documents_delete"
ON public.resident_documents FOR DELETE
TO authenticated
USING (
  uploaded_by = auth.uid()
  OR request_id IN (SELECT id FROM public.requests WHERE user_id = auth.uid())
  OR public.is_staff()
);

-- Notifications: read/update own.
DROP POLICY IF EXISTS "notifications_select_own" ON public.notifications;
CREATE POLICY "notifications_select_own"
ON public.notifications FOR SELECT
TO authenticated
USING (user_id = auth.uid());

DROP POLICY IF EXISTS "notifications_update_own" ON public.notifications;
CREATE POLICY "notifications_update_own"
ON public.notifications FOR UPDATE
TO authenticated
USING (user_id = auth.uid())
WITH CHECK (user_id = auth.uid());

-- Settings: public values are readable by any signed-in user.
DROP POLICY IF EXISTS "settings_select_public" ON public.settings;
CREATE POLICY "settings_select_public"
ON public.settings FOR SELECT
TO authenticated
USING (is_public = true OR public.is_profile_manager());

DROP POLICY IF EXISTS "settings_update_admin" ON public.settings;
CREATE POLICY "settings_update_admin"
ON public.settings FOR UPDATE
TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

-- Audit logs: admins only.
DROP POLICY IF EXISTS "audit_logs_select_admin" ON public.audit_logs;
CREATE POLICY "audit_logs_select_admin"
ON public.audit_logs FOR SELECT
TO authenticated
USING (public.is_admin());

-- ----------------------------------------------------------------------------
-- 6. Analytics views
-- ----------------------------------------------------------------------------
DROP VIEW IF EXISTS public.vw_active_residents CASCADE;
CREATE VIEW public.vw_active_residents AS
SELECT id, email, full_name, mobile, address, birth_date, created_at
FROM public.profiles
WHERE role = 'resident' AND status = 'active';

DROP VIEW IF EXISTS public.vw_pending_requests CASCADE;
CREATE VIEW public.vw_pending_requests AS
SELECT
  r.id, r.tracking_number, r.user_id, r.document_type_id, r.status, r.quantity,
  r.purpose, r.priority, r.created_at, r.updated_at,
  p.full_name, p.mobile, p.email,
  dt.name AS document_name
FROM public.requests r
JOIN public.profiles p ON r.user_id = p.id
JOIN public.document_types dt ON r.document_type_id = dt.id
WHERE r.status IN ('pending', 'processing');

DROP VIEW IF EXISTS public.vw_user_request_stats CASCADE;
CREATE VIEW public.vw_user_request_stats AS
SELECT
  user_id,
  COUNT(*) AS total_requests,
  COUNT(*) FILTER (WHERE status = 'completed') AS completed_requests,
  COUNT(*) FILTER (WHERE status = 'pending') AS pending_requests,
  COUNT(*) FILTER (WHERE status = 'rejected') AS rejected_requests
FROM public.requests
GROUP BY user_id;

DROP VIEW IF EXISTS public.vw_daily_stats CASCADE;
CREATE VIEW public.vw_daily_stats AS
SELECT
  DATE(created_at) AS date,
  COUNT(*) AS total_requests,
  COUNT(*) FILTER (WHERE status = 'completed') AS completed,
  COUNT(*) FILTER (WHERE status = 'rejected') AS rejected,
  COUNT(*) FILTER (WHERE payment_status IN ('paid', 'completed')) AS paid_requests
FROM public.requests
GROUP BY DATE(created_at);

GRANT SELECT ON public.vw_active_residents TO authenticated;
GRANT SELECT ON public.vw_pending_requests TO authenticated;
GRANT SELECT ON public.vw_user_request_stats TO authenticated;
GRANT SELECT ON public.vw_daily_stats TO authenticated;

-- ----------------------------------------------------------------------------
-- 7. Storage buckets and policies
-- ----------------------------------------------------------------------------
-- id-uploads: flat filenames prefixed with the owner's user id,
-- e.g. "<uid>-id-front-<timestamp>.jpg".
-- signed-documents: "<uid>/<request-id>-<timestamp>.<ext>".
INSERT INTO storage.buckets (id, name, public)
VALUES
  ('id-uploads', 'id-uploads', false),
  ('signed-documents', 'signed-documents', false)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "id_uploads_insert" ON storage.objects;
CREATE POLICY "id_uploads_insert"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'id-uploads'
  AND (name LIKE (auth.uid()::text || '%') OR public.is_staff())
);

DROP POLICY IF EXISTS "id_uploads_select" ON storage.objects;
CREATE POLICY "id_uploads_select"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'id-uploads'
  AND (name LIKE (auth.uid()::text || '%') OR public.is_staff())
);

DROP POLICY IF EXISTS "id_uploads_update" ON storage.objects;
CREATE POLICY "id_uploads_update"
ON storage.objects FOR UPDATE
TO authenticated
USING (
  bucket_id = 'id-uploads'
  AND (name LIKE (auth.uid()::text || '%') OR public.is_staff())
);

DROP POLICY IF EXISTS "id_uploads_delete" ON storage.objects;
CREATE POLICY "id_uploads_delete"
ON storage.objects FOR DELETE
TO authenticated
USING (
  bucket_id = 'id-uploads'
  AND (name LIKE (auth.uid()::text || '%') OR public.is_staff())
);

DROP POLICY IF EXISTS "signed_documents_insert" ON storage.objects;
CREATE POLICY "signed_documents_insert"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'signed-documents'
  AND ((storage.foldername(name))[1] = auth.uid()::text OR public.is_staff())
);

DROP POLICY IF EXISTS "signed_documents_select" ON storage.objects;
CREATE POLICY "signed_documents_select"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'signed-documents'
  AND ((storage.foldername(name))[1] = auth.uid()::text OR public.is_staff())
);

DROP POLICY IF EXISTS "signed_documents_update" ON storage.objects;
CREATE POLICY "signed_documents_update"
ON storage.objects FOR UPDATE
TO authenticated
USING (
  bucket_id = 'signed-documents'
  AND ((storage.foldername(name))[1] = auth.uid()::text OR public.is_staff())
);

DROP POLICY IF EXISTS "signed_documents_delete" ON storage.objects;
CREATE POLICY "signed_documents_delete"
ON storage.objects FOR DELETE
TO authenticated
USING (
  bucket_id = 'signed-documents'
  AND ((storage.foldername(name))[1] = auth.uid()::text OR public.is_staff())
);

-- ----------------------------------------------------------------------------
-- 8. Seed data
-- ----------------------------------------------------------------------------
INSERT INTO public.document_types (name, description, price, processing_days, requirements, category) VALUES
  ('Barangay Clearance', 'General-purpose clearance for employment, travel, or other transactions.', 50.00, 1, ARRAY['Valid ID', 'Proof of residency', 'Purpose statement'], 'clearance'),
  ('Certificate of Residency', 'Certifies that the applicant resides in the barangay.', 50.00, 1, ARRAY['Valid ID', 'Proof of residency'], 'certificate'),
  ('Certificate of Indigency', 'Certifies that the applicant is a bona fide indigent resident.', 0.00, 1, ARRAY['Valid ID', 'Proof of residency'], 'certificate'),
  ('Business Clearance', 'Clearance required to operate a business within the barangay.', 100.00, 2, ARRAY['Valid ID', 'Business registration', 'Lease contract or land title'], 'business'),
  ('Barangay ID', 'Official barangay identification card.', 100.00, 3, ARRAY['Birth certificate', 'Valid ID', 'Proof of residency'], 'identification'),
  ('Certificate of Good Moral Character', 'Certifies the applicant''s good standing in the community.', 50.00, 2, ARRAY['Valid ID', 'Certificate of residency'], 'certificate')
ON CONFLICT (name) DO NOTHING;

INSERT INTO public.settings (key, value, description, is_public, category) VALUES
  ('max_requests_per_day', '{"value": 5}', 'Maximum requests a resident can create per day', true, 'request_limits'),
  ('standard_processing_days', '{"value": 3}', 'Default processing time in days', true, 'processing'),
  ('barangay_name', '{"value": "Barangay San Juan"}', 'Name of the barangay', true, 'general'),
  ('barangay_address', '{"value": "123 Main St, City, Province"}', 'Address of the barangay office', true, 'general'),
  ('enable_online_payment', '{"value": false}', 'Enable online payment functionality', true, 'payment'),
  ('stripe_public_key', '{"value": ""}', 'Stripe public key for payments', false, 'payment')
ON CONFLICT (key) DO NOTHING;

-- ----------------------------------------------------------------------------
-- 9. Verification
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  missing TEXT;
BEGIN
  SELECT string_agg(t, ', ') INTO missing
  FROM unnest(ARRAY[
    'profiles', 'document_types', 'requests', 'status_history', 'payments',
    'resident_documents', 'notifications', 'audit_logs', 'settings'
  ]) AS t
  WHERE to_regclass('public.' || t) IS NULL;

  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'Missing tables after migration: %', missing;
  END IF;
END;
$$;
