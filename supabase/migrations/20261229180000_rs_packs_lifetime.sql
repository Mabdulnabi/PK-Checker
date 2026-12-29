-- Co-SciSpace packs never expire (backup of the old rows in public._backup_20261229_rs_faq).
update public.rs_packs set expiry_days = null;
update public.rs_grants set expires_at = null where source = 'purchase';
update public.faqs set
  a_ar = 'لا. نقاط باقات مساعد SciSpace صالحة مدى الحياة، وتبقى في رصيدك حتى تستخدمها.',
  a_en = 'No. Co-SciSpace pack points last a lifetime and stay in your balance until you use them.',
  updated_at = now()
where sort = 250 and badge_en = 'Co-SciSpace';
