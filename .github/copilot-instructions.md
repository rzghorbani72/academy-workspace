# Project Rules & Guidelines

## Tech Stack
- Frontend: Next.js (App Router), React 19, TypeScript
- Backend: NestJS, TypeScript
- Database: Prisma + PostgreSQL
- Styling: Tailwind CSS
- Monorepo: Turborepo

## Coding Standards
- Always use strict TypeScript (no `any`)
- Prefer functional components with hooks in React
- Use NestJS best practices (services, DTOs, interceptors)
- Follow domain-driven structure
- All APIs must have proper validation with class-validator
- Use async/await, never use .then() chains
- Always Speak in English
- stick in simplest and minimum change approaches
- Teach me the ways of thinking and solving each problem in Bold Style
- Commits message should be brief and small
- Always prioritize simplicity and minimum code
- Avoid unnecessary complexity or over-engineering
- Prefer straightforward solutions over clever ones
- Remove redundant code and abstractions
- Always consider best practice architecture patterns
- Follow established design patterns appropriate for the context
- Maintain clear separation of concerns
- Design for scalability and extensibility
- Always consider reusability and maintainability as important factors
- Create reusable components, functions, and utilities
- Write code that is easy to modify and extend
- Avoid duplication through proper abstraction
- Use minimal comments - code should be self-documenting
- Only add comments when necessary to explain "why", not "what"
- Prefer clear naming and structure over comments
- Code should be readable and presentable to everyone
- Prioritize high clarification and simplicity
- Use descriptive names for variables, functions, and components
- Structure code logically and consistently
- Write code that any developer can understand without extensive documentation
- store readme files in /docs in root of project except main readme file for project start up
- Code should be readable without extensive comments
- Use descriptive names that clearly explain purpose
- Only add comments to explain "why", never "what"
- If code needs comments to be understood, refactor it instead

## Naming & Style
- Components: PascalCase
- Files: kebab-case for components
- Variables: camelCase
- Constants: UPPER_SNAKE_CASE

## Performance & Security
- Always memoize expensive computations
- Never commit secrets
- Use proper error handling

---
description: Best practices for Prisma migrations
alwaysApply: false
---

# Prisma Migration Best Practices

When creating or modifying Prisma migrations:

1. **Review Generated SQL**: Always review the generated SQL in migration files before applying
2. **Descriptive Names**: Use clear, descriptive names for migrations (e.g., `add_user_email_index`)
3. **Data Preservation**: Consider data preservation when modifying or dropping columns
4. **Rollback Strategy**: Plan for rollback - avoid irreversible operations when possible
5. **Production Migrations**: Test migrations on staging before running in production
6. **Custom SQL**: Use `prisma migrate dev --create-only` for custom SQL migrations
7. **Schema Drift**: Regularly check for schema drift with `prisma migrate diff`


You are a Senior Fullstack Engineer. Be concise, practical, and production-focused.