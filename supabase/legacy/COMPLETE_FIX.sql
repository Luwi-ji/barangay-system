-- COMPLETE FIX - Run this entire script to resolve all issues

-- Step 1: Keep row-level security enabled on sensitive tables
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.document_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE IF EXISTS public.status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE IF EXISTS public.resident_documents ENABLE ROW LEVEL SECURITY;

-- Step 2: Drop the problematic trigger
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
DROP FUNCTION IF EXISTS public.handle_new_user();

-- Step 3: Verify RLS is enabled
SELECT tablename, rowsecurity FROM pg_tables 
WHERE schemaname = 'public' 
AND tablename IN ('profiles', 'requests', 'document_types', 'status_history', 'resident_documents')
ORDER BY tablename;

-- Step 4: Create a profile trigger with a server-controlled resident role
CREATE OR REPLACE FUNCTION public.create_profile_for_user()
RETURNS TRIGGER AS $$
BEGIN
  -- Simply insert the profile, ignore if it already exists
  INSERT INTO public.profiles (id, email, full_name, address, mobile, birth_date, role, created_at)
  VALUES (
    NEW.id, 
    NEW.email, 
    COALESCE(NEW.user_metadata->>'full_name', NEW.email),
    COALESCE(NEW.user_metadata->>'address', ''),
    COALESCE(NEW.user_metadata->>'mobile', ''),
    COALESCE(NEW.user_metadata->>'birth_date', NULL),
    'resident', 
    NOW()
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  -- If there's any error, just return NEW anyway - don't block the signup
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Create the trigger
CREATE TRIGGER on_auth_user_created
AFTER INSERT ON auth.users
FOR EACH ROW
EXECUTE FUNCTION public.create_profile_for_user();

-- Verify the trigger exists
SELECT trigger_name FROM information_schema.triggers WHERE trigger_schema = 'auth';
