-- FAQs v3: Humanizer free trial is once per account and the package bonus lasts 30 days (not daily);
-- bank transfer is confirmed manually like PayPal.
update public.faqs set
  q_ar = $q$كيف تعمل التجربة المجانية وحدود الأنسنة؟$q$,
  q_en = $q$How do the free trial and AI Humanizer limits work?$q$,
  a_ar = $q$كل حساب جديد يحصل على تجربة مجانية لمرة واحدة فقط: 3 عمليات حتى 500 كلمة للعملية، وبعدها تحتاج إلى شراء باقة كلمات أو باقة فحوصات. الفحوصات التي تشتريها أو تفعّلها بكود تمنحك هدية أنسنة إضافية صالحة لمدة 30 يومًا:
• 5+ فحوصات: 5 عمليات حتى 1,000 كلمة
• 10+ فحوصات: 10 عمليات حتى 1,000 كلمة
• 25+ فحصًا: 25 عملية حتى 3,000 كلمة
• 50+ فحصًا: 50 عملية حتى 5,000 كلمة
• 100+ فحص: عدد غير محدود حتى 10,000 كلمة للعملية
بعد انتهاء العمليات تُخصم الأنسنة من باقة الكلمات، ثم من رصيد الفحوصات (فحص لكل 3,000 كلمة).$q$,
  a_en = $q$Every new account gets a one-time free trial: 3 runs, up to 500 words each. After that you need a word pack or a slots package. Slots you buy or redeem give you an extra Humanizer bonus, valid for 30 days:
• 5+ slots: 5 runs, up to 1,000 words
• 10+ slots: 10 runs, up to 1,000 words
• 25+ slots: 25 runs, up to 3,000 words
• 50+ slots: 50 runs, up to 5,000 words
• 100+ slots: unlimited runs, up to 10,000 words per run
When those runs are used up, humanizing is taken from your word pack, then from your slots (1 slot per 3,000 words).$q$,
  updated_at = now()
where sort = 80 and not archived;
update public.faqs set
  q_ar = $q$هل المشتريات الصغيرة وأكواد الخصم تُحسب في هدية الأنسنة؟$q$,
  q_en = $q$Do small purchases or redeem codes count toward my Humanizer bonus?$q$,
  a_ar = $q$نعم. كل الفحوصات التي اشتريتها أو فعّلتها بكود خلال آخر 30 يومًا تُجمع معًا لتحديد هديتك، سواء كانت باقة كبيرة أو باقات صغيرة متفرقة.$q$,
  a_en = $q$Yes. All slots you bought or redeemed in the last 30 days are added together to set your bonus, whether they came from one big package or several small ones.$q$,
  updated_at = now()
where sort = 90 and not archived;
update public.faqs set
  a_ar = replace(a_ar, $q$ما عدا PayPal.$q$, $q$ما عدا PayPal والتحويل البنكي.$q$),
  a_en = replace(a_en, $q$except PayPal.$q$, $q$except PayPal and bank transfer.$q$),
  updated_at = now()
where sort in (140, 150) and not archived;
update public.faqs set
  a_ar = replace(a_ar, $q$ما عدا PayPal. إذا$q$, $q$ما عدا PayPal والتحويل البنكي. إذا$q$),
  a_en = replace(a_en, $q$except PayPal. If$q$, $q$except PayPal and bank transfer. If$q$),
  updated_at = now()
where sort = 150 and not archived;
update public.faqs set
  q_ar = $q$كم يستغرق تأكيد الدفع عبر PayPal أو التحويل البنكي؟$q$,
  q_en = $q$How long does PayPal or bank transfer confirmation take?$q$,
  a_ar = $q$PayPal والتحويل البنكي هما الوسيلتان الوحيدتان اللتان يُراجع فيهما الدفع يدويًا: بعد الدفع وإدخال رقم العملية (Transaction ID) أو رقم مرجع التحويل، يراجعه فريقنا ويضيف الرصيد إلى حسابك فور التأكد من وصول المبلغ.$q$,
  a_en = $q$PayPal and bank transfer are the only methods reviewed manually: after you pay and enter the Transaction ID or the transfer reference, our team reviews it and adds the balance to your account as soon as the payment is confirmed.$q$,
  updated_at = now()
where sort = 160 and not archived;
