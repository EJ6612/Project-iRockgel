//
//  CategoriesScreen.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import SwiftUI

/// The floating categories panel (SRS R5.1): a back button at the top
/// left and a scrollable list of the categories. Tap one to edit it, + to
/// add one, or swipe to delete. "Other" can be edited but not deleted
/// (SRS R5.4).
struct CategoriesScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var categories: [EventCategory]

    @State private var isAdding = false
    @State private var categoryBeingEdited: EventCategory?
    @State private var categoryToDelete: EventCategory?
    /// False for a viewer in a wedding team, who can't change the plan (SRS R11.1d).
    @Environment(\.canEditPlan) private var canEdit

    var body: some View {
        NavigationStack {
            List(categories.sortedForDisplay) { category in
                Button {
                    categoryBeingEdited = category
                } label: {
                    HStack(spacing: 12) {
                        CategoryBadge(style: CategoryStyle(category))
                        Text(category.name)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(category.events.count == 1 ? "1 event" : "\(category.events.count) events")
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!canEdit)
                .swipeActions {
                    if canEdit && !category.isOther {
                        Button("Delete", systemImage: "trash") {
                            categoryToDelete = category
                        }
                        .tint(.red)
                    }
                }
            }
            .navigationTitle("Categories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // SRS R5.1: a back button at the top left.
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Label("Back", systemImage: "chevron.backward")
                            .labelStyle(.titleAndIcon)
                    }
                }
                // SRS R5.2: add a category.
                if canEdit {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add Category", systemImage: "plus") {
                            isAdding = true
                        }
                    }
                }
            }
            .sheet(isPresented: $isAdding) {
                CategoryEditorScreen(category: nil)
            }
            .sheet(item: $categoryBeingEdited) { category in
                CategoryEditorScreen(category: category)
            }
            .confirmationDialog(
                "Delete this category?",
                isPresented: Binding(isPresent: $categoryToDelete),
                titleVisibility: .visible,
                presenting: categoryToDelete
            ) { category in
                Button("Delete Category", role: .destructive) {
                    CategoryStore.delete(category, in: modelContext)
                }
            } message: { category in
                Text(CategoryStore.deleteMessage(for: category))
            }
        }
        // Floats over the schedule, which shows above it at medium height.
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// A category's emoji on a circle of its colour.
struct CategoryBadge: View {
    let style: CategoryStyle
    var size: CGFloat = 32

    var body: some View {
        Text(style.emoji)
            .font(.system(size: size * 0.55))
            .frame(width: size, height: size)
            .background(style.color, in: Circle())
            .accessibilityHidden(true)
    }
}

/// The sheet for adding or editing a category (SRS R5.2): its name, emoji
/// and colour.
struct CategoryEditorScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    private let category: EventCategory?

    @State private var originalDraft: CategoryDraft
    @State private var draft: CategoryDraft
    @State private var isShowingDeleteDialog = false
    @FocusState private var isNameFocused: Bool

    init(category: EventCategory?) {
        self.category = category
        let draft = category.flatMap { $0.isGone ? nil : CategoryDraft(category: $0) } ?? CategoryDraft()
        _originalDraft = State(initialValue: draft)
        _draft = State(initialValue: draft)
    }

    private var isNewCategory: Bool {
        category == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        VStack(spacing: 6) {
                            CategoryBadge(
                                style: CategoryStyle(
                                    id: "",
                                    name: draft.name,
                                    emoji: draft.emoji,
                                    colorARGB: draft.colorARGB
                                ),
                                size: 64
                            )
                            Text(draft.name.trimmed.isEmpty ? "Category" : draft.name.trimmed)
                                .font(.headline)
                        }
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }

                // SRS R5.2a: required.
                Section("Name") {
                    TextField("Name", text: $draft.name)
                        .focused($isNameFocused)
                        .textInputAutocapitalization(.words)
                }

                // SRS R5.2c: chosen from an emoji picker.
                Section("Emoji") {
                    EmojiPickerGrid(suggestions: CategoryEmojis.suggestions, emoji: $draft.emoji)
                    EmojiField(placeholder: "Or pick any emoji from the keyboard", emoji: $draft.emoji)
                }

                // SRS R5.2b.
                Section("Colour") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 12)], spacing: 12) {
                        ForEach(CategoryColors.choices) { choice in
                            let isSelected = choice.argb == draft.colorARGB
                            Button {
                                draft.colorARGB = choice.argb
                            } label: {
                                Circle()
                                    .fill(Color(argb: choice.argb))
                                    .frame(width: 40, height: 40)
                                    .overlay {
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .fontWeight(.bold)
                                                .foregroundStyle(Color.readableText(onARGB: choice.argb))
                                        }
                                    }
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(choice.name)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 4)
                }

                // SRS R5.4: any category but "Other" can be deleted.
                if let category, !category.isGone, !category.isOther {
                    Section {
                        Button("Delete Category", role: .destructive) {
                            isShowingDeleteDialog = true
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(isNewCategory ? "New Category" : "Edit Category")
            .navigationBarTitleDisplayMode(.inline)
            .editorToolbar(
                hasUnsavedChanges: draft != originalDraft,
                canSave: draft.isValid,
                discardMessage: "Your changes to this category will not be saved.",
                onSave: save
            )
            .confirmationDialog(
                "Delete this category?",
                isPresented: $isShowingDeleteDialog,
                titleVisibility: .visible
            ) {
                Button("Delete Category", role: .destructive, action: delete)
            } message: {
                if let category, !category.isGone {
                    Text(CategoryStore.deleteMessage(for: category))
                }
            }
            .onAppear {
                if isNewCategory {
                    isNameFocused = true
                }
            }
        }
    }

    private func save() {
        let target: EventCategory
        if let category {
            target = category
        } else {
            target = EventCategory(name: "", colorARGB: draft.colorARGB, emoji: draft.emoji)
            modelContext.insert(target)
        }
        draft.apply(to: target)
        try? modelContext.save()
        // Its events' reminders show its emoji (SRS R9.2, R9.6).
        EventReminders.updateAll(inCategory: target.id, in: modelContext)
        dismiss()
    }

    private func delete() {
        guard let category else { return }
        CategoryStore.delete(category, in: modelContext)
        dismiss()
    }
}

#Preview("Categories") {
    CategoriesScreen()
        .modelContainer(PreviewData.container)
}

#Preview("New Category") {
    CategoryEditorScreen(category: nil)
        .modelContainer(PreviewData.container)
}
