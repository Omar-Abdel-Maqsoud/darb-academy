-- صلّح: تعديل الاشتراك (منها قراءة فقط) ماكانش بيتقري تاني
-- السبب: على قاعدة البيانات فيه ٣ نسخ من نفس الدالة operator_plan،
-- و PostgREST مش عارف يختار واحدة، فبيرجّع خطأ 300 وقت القراءة،
-- فالكارت وشاشة الاشتراك بيفتحوا فاضيين والعلامة بترجع من غير ما تتحدد.
-- السطرين اللي تحت بيمسحوا النسختين القديمين، وبنسيب النسخة الأخيرة بس.
-- آمن يتنفّذ أكتر من مرة.

drop function if exists public.operator_plan(uuid, integer, date, boolean);
drop function if exists public.operator_plan(uuid, date, date, integer, integer, boolean);

-- التأكيد: لازم يطلع ١
select count(*) as "نسخ الدالة" from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'operator_plan';
