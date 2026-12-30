-- Darb — the public demo academy is read-only for every visitor (run once)
update public.academies set read_only = true where slug = 'demo-3a6a94';
select slug, read_only from public.academies where slug = 'demo-3a6a94';
