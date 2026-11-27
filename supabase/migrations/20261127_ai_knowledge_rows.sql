-- Move the large approved Q&A array out of ffh_shared_content. Keeping each
-- answer in its existing row makes single-answer edits small and reliable.
DO $$
DECLARE
  source_count integer;
  copied_count integer;
BEGIN
  SELECT coalesce(jsonb_array_length(payload->'qaPairs'), 0)
    INTO source_count
  FROM public.ffh_shared_content
  WHERE content_key = 'ai_knowledge';

  IF source_count IS NULL THEN
    source_count := 0;
  END IF;

  INSERT INTO public.ffh_ai_knowledge (id, question, answer, active, created_by)
  SELECT md5('ffh-ai-knowledge:' || item.ordinality::text)::uuid,
         item.value->>'question',
         item.value->>'answer',
         coalesce((item.value->>'active')::boolean, true),
         'M21954'
  FROM public.ffh_shared_content AS shared
  CROSS JOIN LATERAL jsonb_array_elements(shared.payload->'qaPairs')
    WITH ORDINALITY AS item(value, ordinality)
  WHERE shared.content_key = 'ai_knowledge'
    AND coalesce(item.value->>'question', '') <> ''
    AND coalesce(item.value->>'answer', '') <> ''
  ON CONFLICT (id) DO NOTHING;

  SELECT count(*)
    INTO copied_count
  FROM public.ffh_shared_content AS shared
  CROSS JOIN LATERAL jsonb_array_elements(shared.payload->'qaPairs')
    WITH ORDINALITY AS item(value, ordinality)
  JOIN public.ffh_ai_knowledge AS knowledge
    ON knowledge.id = md5('ffh-ai-knowledge:' || item.ordinality::text)::uuid
  WHERE shared.content_key = 'ai_knowledge';

  IF copied_count <> source_count THEN
    RAISE EXCEPTION 'AI knowledge copy incomplete: expected %, found %', source_count, copied_count;
  END IF;

  UPDATE public.ffh_shared_content
  SET payload = payload - 'qaPairs', updated_at = now(), updated_by = 'M21954'
  WHERE content_key = 'ai_knowledge';
END $$;

CREATE OR REPLACE FUNCTION ffh_private.learning_action(action text, payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  sid text := public.ffh_my_staff_id();
  qid uuid;
  norm text;
  question_text text;
  answer_text text;
  question_row public.ffh_ai_questions%rowtype;
  knowledge_id uuid;
BEGIN
  IF auth.uid() IS NULL OR sid IS NULL THEN
    RAISE EXCEPTION 'Approved login required' USING errcode = '42501';
  END IF;

  IF action = 'state' THEN
    RETURN jsonb_build_object(
      'owner', public.ffh_module_edit('kb'),
      'learned', coalesce((SELECT jsonb_agg(to_jsonb(l)) FROM public.ffh_ai_learned l), '[]'::jsonb),
      'questions', coalesce((
        SELECT jsonb_agg(to_jsonb(q) || jsonb_build_object(
          'requester_name', (SELECT full_name FROM public.ffh_profiles p WHERE p.staff_id = q.requester)
        ) ORDER BY q.created_at DESC)
        FROM public.ffh_ai_questions q
        WHERE public.ffh_module_edit('kb') OR q.requester = sid
      ), '[]'::jsonb)
    );

  ELSIF action = 'ask' THEN
    question_text := trim(payload->>'question');
    norm := trim(lower(regexp_replace(normalize(question_text, NFKC), '[^[:alnum:]ঀ-৿]+', ' ', 'g')));
    IF length(question_text) NOT BETWEEN 1 AND 2000 OR norm = '' THEN RAISE EXCEPTION 'Invalid question'; END IF;
    IF EXISTS (SELECT 1 FROM public.ffh_ai_learned WHERE normalized = norm) THEN
      RETURN jsonb_build_object('answer', (SELECT answer FROM public.ffh_ai_learned WHERE normalized = norm));
    END IF;
    IF (SELECT count(*) FROM public.ffh_ai_questions WHERE requester = sid AND created_at > now() - interval '1 minute') >= 10 THEN
      RAISE EXCEPTION 'Too many questions; try later';
    END IF;
    INSERT INTO public.ffh_ai_questions(requester, question, normalized, draft_answer)
    VALUES (sid, question_text, norm, left(coalesce(payload->>'draft_answer', ''), 10000))
    ON CONFLICT (requester, normalized) DO NOTHING RETURNING id INTO qid;
    IF qid IS NOT NULL THEN
      INSERT INTO public.ffh_notification_jobs(recipient, type, title, body, status, created_by, source_key)
      VALUES ('M21954', 'ai_question', 'AYON AI · New question',
        (SELECT full_name FROM public.ffh_profiles WHERE staff_id = sid) || ' (' || sid || '): ' || question_text,
        'scheduled', sid, 'ai-question:' || qid)
      ON CONFLICT (source_key) WHERE source_key IS NOT NULL DO NOTHING;
    END IF;
    RETURN jsonb_build_object('id', coalesce(qid, (SELECT id FROM public.ffh_ai_questions WHERE requester = sid AND normalized = norm)), 'pending', true);

  ELSIF action = 'answer' THEN
    IF NOT public.ffh_module_edit('kb') THEN RAISE EXCEPTION 'AI_ACCESS required to approve learned answers' USING errcode = '42501'; END IF;
    SELECT * INTO question_row FROM public.ffh_ai_questions WHERE id = (payload->>'id')::uuid FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Question not found'; END IF;
    answer_text := trim(payload->>'answer');
    IF answer_text IS NULL OR length(answer_text) NOT BETWEEN 1 AND 10000 THEN RAISE EXCEPTION 'Answer required'; END IF;
    INSERT INTO public.ffh_ai_learned(normalized, question, answer, approved_by)
    VALUES (question_row.normalized, question_row.question, answer_text, sid)
    ON CONFLICT (normalized) DO UPDATE SET question = excluded.question, answer = excluded.answer, approved_by = sid, updated_at = now();
    UPDATE public.ffh_ai_knowledge
    SET answer = answer_text, active = true, updated_at = now()
    WHERE id = (
      SELECT k.id FROM public.ffh_ai_knowledge k
      WHERE trim(lower(regexp_replace(normalize(k.question, NFKC), '[^[:alnum:]ঀ-৿]+', ' ', 'g'))) = question_row.normalized
      ORDER BY k.created_at, k.id LIMIT 1
    );
    IF NOT FOUND THEN
      INSERT INTO public.ffh_ai_knowledge(question, answer, active, created_by)
      VALUES (question_row.question, answer_text, true, question_row.requester);
    END IF;
    UPDATE public.ffh_ai_questions SET answer = answer_text, status = 'Answered', answered_by = sid, answered_at = now()
    WHERE normalized = question_row.normalized;
    INSERT INTO public.ffh_notification_jobs(recipient, type, title, body, status, created_by, source_key)
    SELECT DISTINCT q.requester, 'ai_answer', 'AYON AI · Your answer', answer_text, 'scheduled', sid,
      'ai-answer:' || q.id || ':' || gen_random_uuid()
    FROM public.ffh_ai_questions q WHERE q.normalized = question_row.normalized;
    RETURN '{"ok":true}';

  ELSIF action IN ('bank', 'delete_question', 'save_answer', 'delete_answer') THEN
    IF NOT public.ffh_module_edit('kb') THEN RAISE EXCEPTION 'AI_ACCESS required to manage the question bank' USING errcode = '42501'; END IF;
    IF action = 'bank' THEN
      RETURN jsonb_build_object('pairs', coalesce((
        SELECT jsonb_agg(to_jsonb(k) ORDER BY k.created_at, k.id) FROM public.ffh_ai_knowledge k
      ), '[]'::jsonb));
    END IF;
    IF action = 'delete_question' THEN
      DELETE FROM public.ffh_ai_questions WHERE id = (payload->>'id')::uuid;
      RETURN '{"ok":true}';
    END IF;

    question_text := trim(payload->>'question');
    norm := trim(lower(regexp_replace(normalize(question_text, NFKC), '[^[:alnum:]ঀ-৿]+', ' ', 'g')));
    IF norm = '' OR question_text IS NULL THEN RAISE EXCEPTION 'Question required'; END IF;
    IF action = 'save_answer' THEN
      answer_text := trim(payload->>'answer');
      IF answer_text IS NULL OR length(answer_text) NOT BETWEEN 1 AND 10000 THEN RAISE EXCEPTION 'Answer required'; END IF;
      IF nullif(payload->>'id', '') IS NOT NULL THEN
        UPDATE public.ffh_ai_knowledge SET answer = answer_text, active = true, updated_at = now()
        WHERE id = (payload->>'id')::uuid RETURNING id INTO knowledge_id;
      ELSE
        SELECT k.id INTO knowledge_id FROM public.ffh_ai_knowledge k
        WHERE trim(lower(regexp_replace(normalize(k.question, NFKC), '[^[:alnum:]ঀ-৿]+', ' ', 'g'))) = norm
        ORDER BY k.created_at, k.id LIMIT 1;
        IF knowledge_id IS NOT NULL THEN
          UPDATE public.ffh_ai_knowledge SET answer = answer_text, active = true, updated_at = now()
          WHERE id = knowledge_id;
        END IF;
      END IF;
      IF knowledge_id IS NULL THEN
        INSERT INTO public.ffh_ai_knowledge(question, answer, active, created_by)
        VALUES (question_text, answer_text, true, sid) RETURNING id INTO knowledge_id;
      END IF;
      INSERT INTO public.ffh_ai_learned(normalized, question, answer, approved_by)
      VALUES (norm, question_text, answer_text, sid)
      ON CONFLICT (normalized) DO UPDATE SET answer = excluded.answer, updated_at = now(), approved_by = sid;
      UPDATE public.ffh_ai_questions SET answer = answer_text, status = 'Answered', answered_by = sid, answered_at = now()
      WHERE normalized = norm;
    ELSE
      IF nullif(payload->>'id', '') IS NOT NULL THEN
        DELETE FROM public.ffh_ai_knowledge WHERE id = (payload->>'id')::uuid;
      ELSE
        DELETE FROM public.ffh_ai_knowledge
        WHERE trim(lower(regexp_replace(normalize(question, NFKC), '[^[:alnum:]ঀ-৿]+', ' ', 'g'))) = norm;
      END IF;
      DELETE FROM public.ffh_ai_learned WHERE normalized = norm;
      DELETE FROM public.ffh_ai_questions WHERE normalized = norm;
    END IF;
    RETURN '{"ok":true}';
  ELSE
    RAISE EXCEPTION 'Unknown learning action';
  END IF;
END
$function$;
