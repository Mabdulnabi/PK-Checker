-- Customer notification when the AI report comes out "*%" (score stored as null) on a document of up to
-- 22,000 words with AI Highlights asked for: the highlights report follows in about two minutes and
-- replaces the AI result. Text approved by the owner on 2027-01-02. Applied live as migration
-- "notify_ai_highlights_pending"; the previous definition is saved in _backup_20270102_hz_funcs.

insert into public._backup_20270102_hz_funcs (name, def)
values ('notify_on_order_status_change', pg_get_functiondef('public.notify_on_order_status_change'::regproc))
on conflict (name) do nothing;

CREATE OR REPLACE FUNCTION public.notify_on_order_status_change()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.status = OLD.status THEN
    RETURN NEW;
  END IF;

  IF NEW.status = 'completed' THEN
    INSERT INTO notifications (user_id, type, title_ar, title_en, body_ar, body_en, related_order_id)
    VALUES (
      NEW.user_id, 'order_completed',
      'طلبك جاهز', 'Your order is complete',
      concat_ws(' — ', NEW.file_name,
                NULLIF(order_scores_text(NEW.similarity_score, NEW.ai_score, NEW.ai_report_url, NEW.check_type, 'ar'), ''),
                'التقرير جاهز للتحميل الآن.'),
      concat_ws(' — ', NEW.file_name,
                NULLIF(order_scores_text(NEW.similarity_score, NEW.ai_score, NEW.ai_report_url, NEW.check_type, 'en'), ''),
                'the report is ready to download now.'),
      NEW.id
    );
    IF NEW.check_type <> 'sim_only' AND NEW.ai_report_url IS NOT NULL AND NEW.ai_score IS NULL
       AND NEW.ai_highlights_url IS NULL AND COALESCE(NEW.ai_highlights, false)
       AND COALESCE(NEW.word_count, 0) BETWEEN 1 AND 22000 THEN
      INSERT INTO notifications (user_id, type, title_ar, title_en, body_ar, body_en, related_order_id)
      VALUES (
        NEW.user_id, 'ai_highlights_pending',
        'جارٍ إعداد تقرير تفصيلي للذكاء الاصطناعي', 'Your detailed AI report is being prepared',
        NEW.file_name || ' — ظهرت نسبة الذكاء الاصطناعي في تقريرك بالرمز (‎*%)، وهو ما يعني أنها أقل من 20%. ولأن مستندك لا يتجاوز 22,000 كلمة، سيُنشأ له تلقائيًا تقرير AI Highlights يحدد المقاطع المرصودة بدقة، ويحل محل تقرير الذكاء الاصطناعي الحالي خلال دقيقتين تقريبًا. لا يلزمك أي إجراء.',
        NEW.file_name || ' — Your report shows the AI score as (*%), which means it is below 20%. Because your document does not exceed 22,000 words, an AI Highlights report that marks the detected passages will be generated automatically and will replace the current AI report within about two minutes. No action is needed on your part.',
        NEW.id
      );
    END IF;
  ELSIF NEW.status = 'error' OR NEW.status = 'failed_invalid' THEN
    INSERT INTO notifications (user_id, type, title_ar, title_en, body_ar, body_en, related_order_id)
    VALUES (
      NEW.user_id, 'order_rejected',
      'تم رفض طلبك', 'Your order was rejected',
      NEW.file_name || ' — تم رفض الطلب وإعادة الكريديت إلى رصيدك.',
      NEW.file_name || ' — the order was rejected and credits were refunded.',
      NEW.id
    );
  ELSIF NEW.status = 'pending' OR NEW.status = 'processing' THEN
    INSERT INTO notifications (user_id, type, title_ar, title_en, body_ar, body_en, related_order_id)
    VALUES (
      NEW.user_id, 'order_processing',
      'طلبك قيد الفحص', 'Your order is processing',
      NEW.file_name || ' — بدأ الفحص الآن، النتيجة خلال دقائق.',
      NEW.file_name || ' — processing started, results in a few minutes.',
      NEW.id
    );
  END IF;

  RETURN NEW;
END;
$function$;
