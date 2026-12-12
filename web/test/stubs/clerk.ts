// Stands in for Clerk in tests: nobody is signed in, and the tests insert user rows themselves.
export const auth = async () => ({ userId: null });
export const clerkClient = async () => {
  throw new Error("Clerk isn't available in tests; insert the user row first.");
};
