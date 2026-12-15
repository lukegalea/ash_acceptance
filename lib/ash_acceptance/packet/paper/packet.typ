// The packet's title and contents, then every criterion and journey run as a
// read-back-labelled section. Screenshots are printed after their run's steps.
#import "paper.typ": *
#import "paper-sections.typ": paper-section, paper-outline
#import "paper-figures.typ": paper-section-figures

#show: paper-setup
#paper-title()
// The schema's document-level fields (candidate, tree): drawn, so read-back
// measures them.
#paper-fields()
#paper-outline()
#for i in range(paper-data.sections.len()) {
  paper-section(i)
  paper-section-figures(paper-data.sections.at(i))
}
#paper-finish()
