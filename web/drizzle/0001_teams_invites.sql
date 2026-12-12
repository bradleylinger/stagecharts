ALTER TABLE "teams" ADD COLUMN "invite_code" text;--> statement-breakpoint
ALTER TABLE "teams" ADD CONSTRAINT "teams_invite_code_unique" UNIQUE("invite_code");