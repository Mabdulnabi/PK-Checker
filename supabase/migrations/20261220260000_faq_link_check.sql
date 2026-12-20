-- The New Check tab's address is now /check (the old /new-check still opens it).
UPDATE public.faqs SET link_href = '/check' WHERE link_href = '/new-check';
