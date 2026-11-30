-- Sample reviews to preview the Reviews page (source = 'demo'): shown only to testing accounts and admins,
-- never on the home page, never counted for customers. Removed from the admin Reviews tab ("Delete all samples").
INSERT INTO public.public_reviews (full_name, rating, title, comment, about, source, approved, show_on_landing, created_at, admin_reply, admin_reply_at)
SELECT v.* FROM (VALUES
  ('Ahmed Samir', 5, 'سريع وموثوق', 'رفعت الرسالة وجالي تقرير التشابه والذكاء الاصطناعي في أقل من ربع ساعة. التقرير رسمي ومحدش احتفظ بالملف.', 'فحص Turnitin (اقتباس + ذكاء اصطناعي)', 'demo', true, false, now() - interval '2 days', 'شكرًا لثقتك يا أحمد، بالتوفيق في المناقشة 🌟', now() - interval '2 days'),
  ('Sarah Mitchell', 5, 'Exactly what I needed', 'Got the official similarity and AI reports within minutes. Clean PDF, no repository, and the support team answered right away.', 'Turnitin check (Plag + AI)', 'demo', true, false, now() - interval '4 days', NULL, NULL),
  ('منة الله حسن', 5, 'أحسن من أي مكان جربته', 'كنت قلقانة من نسبة الذكاء الاصطناعي، التقرير وضح الجمل بالظبط وعرفت أعدّل قبل التسليم.', 'باقة 10 فحوصات', 'demo', true, false, now() - interval '6 days', 'سعداء إن التقرير ساعدك يا منة 💙', now() - interval '6 days'),
  ('Omar Khalid', 5, 'Fast and professional', 'Third time using it for my assignments. Reports arrive fast and the price per check is great with the 10-file pack.', '10 checks package', 'demo', true, false, now() - interval '8 days', NULL, NULL),
  ('يوسف عبد الرحمن', 4, 'خدمة ممتازة', 'الفحص سريع والتقرير واضح. اتمنى يبقى فيه باقات أكبر للمكاتب.', 'باقة 25 فحص', 'demo', true, false, now() - interval '10 days', 'شكرًا يا يوسف، ضفنا باقات 50 و100 و200 ملف 👌', now() - interval '9 days'),
  ('Lina Haddad', 5, 'Grammarly at a fair price', 'Got my Grammarly Pro account the same day and it works perfectly. Will renew next month.', 'Grammarly Pro — 1 month', 'demo', true, false, now() - interval '12 days', NULL, NULL),
  ('محمود فتحي', 5, 'التسليم فوري', 'اشتريت Quillbot Premium واستلمت البيانات في دقايق. شغال تمام.', 'Quillbot Premium — شهر', 'demo', true, false, now() - interval '14 days', NULL, NULL),
  ('Daniel Brooks', 5, 'Reliable for my thesis', 'I checked every chapter before submitting. Excluding quotes and references made the result much more accurate.', 'Turnitin check (Plag + AI)', 'demo', true, false, now() - interval '17 days', 'Thanks Daniel, good luck with your thesis!', now() - interval '16 days'),
  ('نورهان مصطفى', 5, 'دعم فني محترم', 'كان عندي مشكلة في الدفع ورد عليا الدعم في دقيقتين وحلوها. خدمة تستاهل.', 'شحن المحفظة', 'demo', true, false, now() - interval '19 days', NULL, NULL),
  ('Hassan Ali', 5, 'Great for students', 'Arabic and English documents both worked fine. The AI report is clear and easy to read.', '5 checks package', 'demo', true, false, now() - interval '22 days', NULL, NULL),
  ('رنا إبراهيم', 5, 'Scispace ممتاز', 'اشتراك Scispace ساعدني جدًا في البحث، والسعر أقل بكتير من الرسمي.', 'Scispace Premium — شهر', 'demo', true, false, now() - interval '25 days', 'نورتينا يا رنا 🙏', now() - interval '24 days'),
  ('Karim Mansour', 4, 'Very good', 'Smooth experience overall. The report took around 20 minutes at a busy time, but the result was accurate.', 'Turnitin check (Plag + AI)', 'demo', true, false, now() - interval '28 days', NULL, NULL),
  ('هدير سامي', 5, 'هرجعلكم تاني', 'طريقة الدفع بإنستاباي سهلة جدًا والرصيد نزل فورًا.', 'باقة فحص واحد', 'demo', true, false, now() - interval '31 days', NULL, NULL),
  ('Emily Carter', 5, 'Highly recommend', 'Simple upload, quick results and the files are deleted after. Exactly the privacy I wanted.', '10 checks package', 'demo', true, false, now() - interval '35 days', NULL, NULL),
  ('عبد الله الشمري', 5, 'تعامل راقي', 'خدمة سريعة وتقارير رسمية، والأسعار مناسبة للطلاب.', 'فحص Turnitin (اقتباس + ذكاء اصطناعي)', 'demo', true, false, now() - interval '40 days', NULL, NULL)
) AS v(full_name, rating, title, comment, about, source, approved, show_on_landing, created_at, admin_reply, admin_reply_at)
WHERE NOT EXISTS (SELECT 1 FROM public.public_reviews WHERE source = 'demo');
